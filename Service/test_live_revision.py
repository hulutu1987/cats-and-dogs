"""Use actual HTTP connections and separate SQLite transactions on loopback."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import http.client
from pathlib import Path
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

from moderation import suspend
import server
from storage import connect, initialize
import test_service


class RevisionWatchTests(unittest.TestCase):
    account = test_service.MobileServiceTests.account
    call = test_service.MobileServiceTests.call
    publish = test_service.MobileServiceTests.publish
    comment = test_service.MobileServiceTests.comment

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.database = Path(work.name) / "sync.sqlite3"
        initialize(self.database)
        self.server = server.Server(("127.0.0.1", 0), self.database)
        self.watch = self.server.watches[str(self.database)]
        self.pool = ThreadPoolExecutor(max_workers=8)
        worker = threading.Thread(target=self.server.serve_forever, args=(.015,), daemon=True)
        worker.start()
        self.addCleanup(self.pool.shutdown)
        self.addCleanup(worker.join)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_port}/v1"
        user = self.account("蓝莓")
        self.a = user["token"]
        self.id = user["user"]["id"]
        self.b = self.account("栗子")["token"]

    def test_detail_snapshot_and_revocation(self):
        pid = self.publish(self.a)["id"]
        cid = self.comment(self.b, pid)["id"]
        path = f"/posts/{pid}/detail?selected={cid}"
        item = self.call("GET", path, self.b)
        self.assertEqual(item["comments"]["items"], [item["selected"]])
        self.assertEqual(item["post"]["commentCount"], 1)
        self.assertEqual(item["revision"], self.call("GET", "/revision", self.b)["revision"])
        self.call("PATCH", "/me", self.a, {"name":"小蓝莓", "bio":""})
        again = self.call("GET", path, self.b)
        self.assertNotEqual(item["trendAccess"], again["trendAccess"])
        self.assertEqual(again["post"]["authorName"], "小蓝莓")
        self.call("PATCH", f"/posts/{pid}", self.a, {"visibility":"private"})
        self.call("GET", path, self.b, expected=404)

    def until_waiters(self, count):
        end = time.monotonic() + 1.5
        while time.monotonic() < end:
            with self.watch.changed:
                if sum(self.watch.pending.values()) == count:
                    return
            time.sleep(.003)
        self.fail(f"expected {count} pending HTTP requests")

    @staticmethod
    def url(state, wait=8):
        return f"/revision?since={state['revision']}&wait={wait}"

    def pending(self, token, status=200):
        before = self.call("GET", "/revision", token)
        result = self.pool.submit(self.call, "GET", self.url(before), token, expected=status)
        self.until_waiters(1)
        return before, result

    def test_social_writes_wake_immediately_and_preserve_ranking_cycle(self):
        # Eliminate periodic fallback so a passing test requires post-commit signalling.
        self.watch.check_interval = 8

        def change(write, reader):
            before, result = self.pending(reader)
            item = write()
            observed = result.result(timeout=1)
            self.assertGreater(observed["revision"], before["revision"])
            self.assertEqual(observed, self.call("GET", "/revision", reader))
            self.assertEqual(observed["trendAccess"], before["trendAccess"])
            return item

        node = change(lambda: self.publish(self.a, "#海边漫步#"), self.b)
        pid = node["id"]
        post = "/posts/" + pid
        author = "/users/" + self.id + "/follow"
        change(lambda: self.call("PUT", author, self.b, {"postId":pid}), self.a)
        change(lambda: self.call("DELETE", author, self.b), self.a)
        comment = change(lambda: self.comment(self.b, pid), self.a)
        path = post + "/comments/" + comment["id"] + "/reaction"
        change(lambda: self.call("PUT", path, self.a, {"value":1}), self.b)
        change(lambda: self.call("POST", post + "/repost", self.b, {"requestId":"share"}), self.a)
        with patch("trends.now", return_value=int(time.time())) as clock:
            board = self.call("GET", "/trends", self.a)
            for value in (1, -1, 0, 1):
                item = change(lambda: self.call("PUT", post + "/reaction", self.b, {"value":value}), self.a)
                self.assertEqual(item["myReaction"], value)
            unchanged = self.call("GET", "/trends", self.a)
            self.assertEqual(unchanged, board)
            clock.return_value = board["nextRefreshAt"]
            updated = self.call("GET", "/trends", self.a)
            self.assertEqual(updated["cats"][0]["catLikes"], 1)
            self.assertEqual(updated["nextRefreshAt"], board["nextRefreshAt"] + 600)

    def test_heartbeat_ignores_duplicate_writes_and_reads_hold_no_wal_lock(self):
        post = "/posts/" + self.publish(self.a)["id"]
        self.call("PUT", post+"/reaction", self.b, {"value":1})
        state = self.call("GET", "/revision", self.a)
        epoch = self.watch.epoch
        start = time.monotonic()
        poll = self.pool.submit(self.call, "GET", self.url(state, 1), self.a)
        self.until_waiters(1)
        self.call("PUT", post+"/reaction", self.b, {"value":1})
        self.call("PUT", post+"/reaction", self.b, {"value":2}, 400)
        self.call("PUT", post+"/view", self.b, {})
        with closing(connect(self.database)) as db:
            db.execute("PRAGMA busy_timeout=150")
            self.assertEqual(db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0], 0)
        self.assertEqual(epoch, self.watch.epoch)
        self.assertEqual(poll.result(timeout=2), state)
        self.assertGreaterEqual(time.monotonic() - start, .96)
        self.until_waiters(0)

    def test_write_between_snapshot_and_sleep_cannot_be_lost(self):
        state = self.call("GET", "/revision", self.a)
        self.watch.check_interval = 8
        captured, proceed = threading.Event(), threading.Event()
        real_api = server.api

        def pause_first_read(db, method, path, *args, **kwargs):
            result = real_api(db, method, path, *args, **kwargs)
            if path == "/revision" and not captured.is_set():
                captured.set()
                proceed.wait(3)
            return result

        with patch("server.api", side_effect=pause_first_read):
            poll = self.pool.submit(self.call, "GET", self.url(state), self.a)
            try:
                self.assertTrue(captured.wait(1))
                self.publish(self.b)
            finally:
                proceed.set()
            self.assertGreater(poll.result(timeout=1)["revision"], state["revision"])

    def test_logout_and_external_suspension_revalidate_waiting_sessions(self):
        self.watch.check_interval = 8
        state, poll = self.pending(self.a, 401)
        self.call("POST", "/auth/logout", self.a, {})
        self.assertEqual(poll.result(timeout=1)["error"], "unauthorized")
        self.assertEqual(self.call("GET", "/revision", self.b), state)
        self.watch.check_interval = .5
        other = self.call("GET", "/me", self.b)
        _, poll = self.pending(self.b, 401)
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            suspend(db, int(other["id"]), "测试外部停用")
        self.assertEqual(poll.result(timeout=1.5)["error"], "unauthorized")

    def test_fanout_visibility_changes_and_backpressure(self):
        self.watch.max_waiters = 2
        state, first = self.pending(self.a)
        url = self.url(state)
        second = self.pool.submit(self.call, "GET", url, self.b)
        self.until_waiters(2)
        self.assertEqual(self.call("GET", url, self.b, expected=503)["error"], "sync_busy")
        self.assertEqual(self.call("GET", "/revision?since=0&wait=8", self.a), state)
        self.call("POST", "/blocks", self.b, {"userId":self.id})
        updated = first.result(timeout=1)
        self.assertEqual(second.result(timeout=1), updated)
        self.assertNotEqual(updated["trendAccess"], state["trendAccess"])
        self.until_waiters(0)

    def test_cancelled_http_connection_releases_capacity(self):
        self.watch.max_per_session = 1
        state = self.call("GET", "/revision", self.a)
        client = http.client.HTTPConnection(*self.server.server_address, timeout=2)
        try:
            client.request("GET", "/v1"+self.url(state), headers={"Authorization":"Bearer "+self.a})
            self.until_waiters(1)
            self.call("GET", self.url(state), self.a, expected=503)
        finally:
            client.close()
        self.until_waiters(0)
        self.assertEqual(self.call("GET", self.url(state,0), self.a), state)

    def test_query_validation_and_legacy_immediate_read(self):
        state = self.call("GET", "/revision", self.a)
        self.assertEqual(set(state), {"revision", "trendAccess"})
        self.call("GET", self.url(state), expected=401)
        self.assertEqual(self.call("GET", "/revision?since=9223372036854775807&wait=8", self.a), state)
        for q in ("since=1","wait=8","since=-1&wait=1","since=1&wait=9","since=0&wait=0.5",
                  "since=1&wait=-1","since=9223372036854775808&wait=0","since=1&wait=",
                  "since=１&wait=1","since=1&since=1&wait=0","wait=0&since=0&wait=8","since=2&user=1"):
            with self.subTest(query=q):
                self.call("GET", "/revision?"+q.replace("１","%EF%BC%91"), self.a, expected=400)
        self.call("GET", self.url(state), self.a, {}, expected=400)
        self.until_waiters(0)
