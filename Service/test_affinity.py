"""Private pet affinity, equal reactions and compatibility with older local stores."""
from contextlib import closing
from pathlib import Path
import tempfile
import threading
import unittest
from uuid import uuid4

from moderation import review, suspend
from profiles import affinity_result
from push_worker import deliver_one
from server import Server
from storage import AGREEMENT_VERSIONS, connect, initialize, now
import test_service


class PetAffinityTests(unittest.TestCase):
    call = test_service.MobileServiceTests.call
    account = test_service.MobileServiceTests.account
    publish = test_service.MobileServiceTests.publish
    comment = test_service.MobileServiceTests.comment

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.database = Path(tmp.name) / "affinity.sqlite3"
        initialize(self.database)
        self.server = Server(("127.0.0.1", 0), self.database)
        worker = threading.Thread(target=self.server.serve_forever, args=(0.01,), daemon=True)
        worker.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_port}/v1"
        self.a, self.b = self.account("作者"), self.account("读者")
        self.author, self.reader = self.a["token"], self.b["token"]

    def assert_affinity(self, token, samples, cat, camp):
        self.assertEqual(self.call("GET", "/me", token)["petAffinity"],
                         {"samples":samples, "cat":cat, "dog":100-cat, "camp":camp})

    def repost(self, token, pid):
        return self.call("POST", f"/posts/{pid}/repost", token, {"requestId":uuid4().hex})["id"]

    def test_owner_only_cannot_choose_and_utc_percent_thresholds(self):
        empty = {"samples":0, "cat":50, "dog":50, "camp":"exploring"}
        self.assertEqual(self.a["user"]["petAffinity"], empty)
        for cats, total, cat, camp in [(0,1,0,"exploring"), (2,2,100,"exploring"), (2,3,67,"cat"),
                                       (1,3,33,"dog"), (9,20,45,"balanced"), (11,20,55,"balanced"),
                                       (109,200,55,"balanced"), (111,200,56,"cat"), (44,100,44,"dog")]:
            self.assertEqual(affinity_result(cats, total),
                             {"cat":cat, "dog":100-cat, "samples":total, "camp":camp})
        account = {"email":"rejected@example.test", "password":"temporary", "name":"未创建"}
        bio = {"name":"修改", "bio":"试试"}
        for selected in ({"camp":"dog"}, {"petAffinity":{"cat":100}}, {"petCamp":"cat"}):
            self.call("POST", "/auth/register", body=account | selected, expected=400)
            self.call("PATCH", "/me", self.reader, bio | selected, 400)
        self.assertEqual(self.call("GET", "/me", self.reader)["name"], "读者")
        self.assertEqual(self.call("PATCH", "/me", self.reader, bio)["petAffinity"], empty)
        post = self.publish(self.author)["id"]
        link = self.call("POST", "/me/profile-link", self.author, {})["token"]
        for route in ("/profiles/"+link, "/users/"+self.a["user"]["id"]+"?postId="+post):
            for who in (self.author, self.reader):
                self.assertNotIn("petAffinity", self.call("GET", route, who))
        login = self.call("POST", "/auth/login", body={"email":self.a["user"]["email"],
                          "password":"local_pass1234","deviceClass":"tablet"})
        self.assertEqual(login["user"]["petAffinity"], {"cat":100, "dog":0, "samples":1, "camp":"exploring"})

    def test_readers_originals_reposts_and_conversations_are_deduplicated(self):
        source = [self.publish(self.author)["id"] for _ in range(3)]
        self.assert_affinity(self.author, 3, 100, "cat")
        copy = self.repost(self.account("转发者")["token"], source[0])
        for pid in source + [source[0], copy]:
            self.call("PUT", "/posts/"+pid+"/view", self.reader, {})
        self.assert_affinity(self.reader, 3, 100, "cat")
        self.assertEqual(self.call("GET", "/me", self.reader)["publication"]["postCount"], 0)
        self.comment(self.reader, source[0])
        self.comment(self.reader, source[0])
        self.comment(self.reader, copy)
        self.repost(self.reader, source[0])
        self.repost(self.reader, copy)
        self.assert_affinity(self.reader, 5, 60, "cat")
        path = "/posts/"+source[1]+"/reaction"
        for value, cat, camp in ((-1,50,"balanced"), (-1,50,"balanced"), (1,67,"cat")):
            self.call("PUT",path,self.reader,{"value":value})
            self.assert_affinity(self.reader, 6, cat, camp)
        self.call("PUT",path,self.reader,{"value":0})
        self.assert_affinity(self.reader, 5, 60, "cat")
        # Hiding the source excludes the views, comments and every repost.
        self.call("PATCH", "/posts/"+source[0], self.author, {"visibility":"private"})
        self.assert_affinity(self.reader, 2, 100, "exploring")
        self.call("POST", "/blocks", self.author, {"userId":self.b["user"]["id"]})
        self.assert_affinity(self.reader, 0, 50, "exploring")

    def test_self_events_pending_media_and_hidden_reply_chain(self):
        source = self.publish(self.author)["id"]
        self.publish(self.author, visibility="private")
        pending = self.publish(self.author, imageBase64=test_service.PIXEL)
        self.call("PUT", "/posts/"+source+"/view", self.author, {})
        self.call("PUT", "/posts/"+source+"/reaction", self.author, {"value":-1})
        parent = self.comment(self.author, source)["id"]
        self.call("PUT", f"/posts/{source}/comments/{parent}/reaction", self.author, {"value":-1})
        self.assert_affinity(self.author, 1, 100, "exploring")
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            review(db,"post",int(pending["id"]),"approve","已核对照片。",pending["version"])
        self.assert_affinity(self.author, 2, 100, "exploring")
        third = self.account("互动者")
        repost = self.repost(third["token"], source)
        self.call("PUT", "/posts/"+repost+"/view", self.author, {})
        self.call("PUT", "/posts/"+repost+"/reaction", self.author, {"value":-1})
        self.comment(self.author, repost)
        self.assert_affinity(self.author, 2, 100, "exploring")
        root = self.comment(third["token"], source)["id"]
        reply = self.comment(self.author, source, parent=root)["id"]
        self.comment(self.reader, source, parent=reply)
        self.call("PUT", f"/posts/{source}/comments/{reply}/reaction", self.reader, {"value":-1})
        self.repost(self.reader, source)
        self.assert_affinity(self.reader, 3, 0, "dog")
        self.call("POST", "/blocks", self.reader, {"userId":third["user"]["id"]})
        self.assert_affinity(self.reader, 1, 0, "exploring")
        self.call("DELETE", "/blocks/"+third["user"]["id"], self.reader)
        self.assert_affinity(self.reader, 3, 0, "dog")
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            suspend(db, int(self.a["user"]["id"]), "测试暂停公开内容")
        self.assert_affinity(self.reader, 0, 50, "exploring")

    def test_equal_positive_notifications_and_outbox_for_posts_and_comments(self):
        post = self.publish(self.author)["id"]
        cid = self.comment(self.author, post)["id"]
        remaining = {token:self.call("POST","/posts/quote",token,{"kind":"standard"})["remaining"] for token in (self.author,self.reader)}
        with closing(connect(self.database)) as db:
            for target, label, platform in (("", "贴文", "apns"), ("/comments/"+cid, "评论", "fcm")):
                registration = {"platform":platform,"token":"ba"*32}
                self.call("PUT","/me/push",self.author,registration)
                route = f"/posts/{post}{target}/reaction"
                for value, kind, pet in ((1, "like", "猫猫赞"), (-1, "dislike", "狗狗赞")):
                    for _ in range(2):
                        item = self.call("PUT",route,self.reader,{"value":value})
                        self.assertEqual((item["likes"],item["dislikes"],item["myReaction"]),
                                         (int(value==1),int(value==-1),value))
                    notices = self.call("GET","/notifications",self.author)["items"]
                    self.assertEqual(len(notices),1)
                    notice = notices[0]
                    self.assertEqual(notice["kind"],kind)
                    self.assertEqual(notice["message"],f"给你的{label}点了{pet}")
                    self.assertEqual(notice["commentId"],cid if target else None)
                    jobs = []
                    self.assertTrue(deliver_one(db,lambda job:jobs.append(job) or "sent"))
                    self.assertEqual(jobs, [registration | {"notificationId":notice["id"]}])
                    self.assertFalse(deliver_one(db,lambda job:self.fail("重复推送")))
                    self.assert_affinity(self.reader,1,100 if value==1 else 0,"exploring")
                    for token, points in ((self.author,2),(self.reader,1)):
                        score = self.call("GET","/me",token)["score"]
                        self.assertEqual(score["value"],None if target else points)
                        self.assertEqual(self.call("POST","/posts/quote",token,{"kind":"standard"})["remaining"],remaining[token])
                # Switching then withdrawing before delivery must also cancel staged pushes.
                self.call("PUT",route,self.reader,{"value":1})
                cleared = self.call("PUT",route,self.reader,{"value":0})
                self.assertEqual((cleared["likes"],cleared["dislikes"],cleared["myReaction"]),(0,0,0))
                self.assertFalse(deliver_one(db,lambda job:self.fail("已取消的赞仍在推送")))
                self.assertEqual(self.call("GET","/notifications",self.author)["items"],[])
                self.assert_affinity(self.reader,0,50,"exploring")
                self.assertIsNone(self.call("GET","/me",self.author)["score"]["value"])

    def test_reaction_revision_pair_tracks_atomic_progress_and_other_writes(self):
        post = self.publish(self.author)["id"]
        comment = self.comment(self.author,post)["id"]
        for path in (f"/posts/{post}", f"/posts/{post}/comments/{comment}"):
            previous = self.call("GET","/posts",self.reader)["revision"]
            for value, changed in ((0,False),(1,True),(1,False),(-1,True),(0,True)):
                response = self.call("PUT",path+"/reaction",self.reader,{"value":value})
                self.assertEqual(response["reactionBaseRevision"], previous)
                current = self.call("GET","/revision",self.reader)["revision"]
                self.assertEqual(response["reactionRevision"], current)
                self.assertEqual(current>previous,changed)
                previous = current
            self.comment(self.author,post)
            item = self.call("PUT",path+"/reaction",self.reader,{"value":-1})
            self.assertGreater(item["reactionBaseRevision"],previous)
            self.assertGreater(item["reactionRevision"],item["reactionBaseRevision"])
            fetched = self.call("GET",path,self.reader)
            self.assertNotIn("reactionBaseRevision",fetched)
            self.assertNotIn("reactionRevision",fetched)

    def test_trend_counts_match_scoped_heat_for_both_likes(self):
        text = "#双份欢喜# #双份欢喜#"
        post = self.publish(self.author,text)["id"]
        other = self.account("另一个读者")
        observer = self.account("旁观者")["token"]
        route = f"/posts/{post}/reaction"

        from unittest.mock import patch
        tick = now()
        def check(cats, dogs):
            nonlocal tick
            tick += 600
            with patch("trends.now",return_value=tick):
                results = self.call("GET","/trends",observer)["items"]
            self.assertEqual(results,[{"topic":"双份欢喜","postCount":1,
                                       "catLikes":cats,"dogLikes":dogs,"score":2+6*(cats+dogs)}])

        check(0,0)
        self.call("PUT",route,self.author,{"value":1})
        cid = self.comment(self.author,post)["id"]
        self.call("PUT",f"/posts/{post}/comments/{cid}/reaction",self.reader,{"value":-1})
        check(0,0)
        self.call("PUT",route,self.reader,{"value":1})
        self.call("PUT",route,other["token"],{"value":-1})
        check(1,1)
        self.call("PUT",route,self.reader,{"value":-1})
        check(0,2)
        self.call("POST","/blocks",observer,{"userId":other["user"]["id"]})
        check(0,1)
        self.call("DELETE","/blocks/"+other["user"]["id"],observer)
        check(0,2)
        self.call("POST","/blocks",self.author,{"userId":other["user"]["id"]})
        check(0,1)
        self.call("PUT",route,self.reader,{"value":0})
        check(0,0)

    def test_activity_window_excludes_old_and_future_data_without_touching_unchanged_likes(self):
        post = self.publish(self.author)["id"]
        cid = self.comment(self.author, post)["id"]
        self.call("PUT", "/posts/"+post+"/view", self.reader,{})
        self.comment(self.reader,post)
        self.repost(self.reader,post)
        targets = [f"/posts/{post}/reaction", f"/posts/{post}/comments/{cid}/reaction"]
        for path in targets:
            self.call("PUT",path,self.reader,{"value":1})
        self.assert_affinity(self.reader,5,60,"cat")
        day = now()//86400
        with closing(connect(self.database)) as db:
            for timestamp, samples in [((day-29)*86400,5),((day-29)*86400-1,0),((day+1)*86400,0)]:
                db.execute("UPDATE posts SET created=?", (timestamp,))
                db.execute("UPDATE post_views SET day=?", (timestamp//86400,))
                db.execute("UPDATE comments SET created=?", (timestamp,))
                for table in ("post_votes", "comment_votes"):
                    db.execute(f"UPDATE {table} SET changed_at=?", (timestamp,))
                for path in targets:
                    self.call("PUT",path,self.reader,{"value":1})
                self.assert_affinity(self.reader,samples,60 if samples else 50,"cat" if samples else "exploring")
                self.assert_affinity(self.author,int(samples>0),100 if samples else 50,"exploring")

    def test_legacy_comment_likes_only_import_known_timestamps_once(self):
        pid = self.publish(self.author)["id"]
        comments = [self.comment(self.author,pid)["id"] for _ in range(2)]
        for cid in comments:
            self.call("PUT",f"/posts/{pid}/comments/{cid}/reaction",self.reader,{"value":-1})
        with closing(connect(self.database)) as db:
            db.execute("DROP INDEX comment_vote_participant")
            db.execute("ALTER TABLE comment_votes DROP COLUMN changed_at")
            db.execute("DELETE FROM notifications WHERE comment=?", (comments[1],))
            timestamp = now()-86400
            db.execute("UPDATE notifications SET created=?", (timestamp,))
        for _ in range(2):
            initialize(self.database)
            with closing(connect(self.database)) as db:
                rows = db.execute("SELECT value,changed_at FROM comment_votes ORDER BY target").fetchall()
                self.assertEqual([tuple(row) for row in rows],[(-1,timestamp),(-1,None)])
            self.assert_affinity(self.reader,1,0,"exploring")
            self.assertTrue(all(item["dislikes"]==1 for item in
                                self.call("GET",f"/posts/{pid}/comments",self.author)["items"]))

    def test_old_development_consent_remains_exact_and_mixed_versions_fail(self):
        for version in ("2026-11-30", "2026-12-17", "2026-12-17.2", "2026-12-17.3"):
            data = {"name":"历史账号"+version.replace(".","-"), "email":uuid4().hex+"@example.test", "password":"local-example",
                    "privacyVersion":version, "termsVersion":version}
            if version != AGREEMENT_VERSIONS["privacyVersion"]:
                self.call("POST","/auth/register",body=data | {"termsVersion":AGREEMENT_VERSIONS["termsVersion"]},expected=400)
            result = self.call("POST","/auth/register",body=data)
            with closing(connect(self.database)) as db:
                receipt = db.execute("SELECT terms_version,privacy_version FROM agreement_receipts WHERE owner=?",
                                     (result["user"]["id"],)).fetchone()
                self.assertEqual(tuple(receipt),(version,version))
