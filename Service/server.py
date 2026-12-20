#!/usr/bin/env python3
"""Start the isolated cats&dogs service on loopback. No external services or accounts."""
import argparse
from collections import defaultdict, deque
import gzip
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
import re
import select
import sys
import sqlite3
import threading
import time
from urllib.parse import parse_qs, urlsplit

import public_support
import post_sharing
from contextlib import closing

from media import MediaRange, RangeError, AUDIO_LIMIT, VIDEO_LIMIT
from api import api, current_user, prepare_request, request_hash
from storage import ApiError, bad, connect, digest, initialize, missing, revision


DEFAULT_DB = Path(__file__).resolve().parent / ".local" / "development.sqlite3"
def body_limit(path):
    if path in ("/auth/register", "/me"):
        # A 48 KiB avatar expands to 64 KiB of Base64. Some JSON encoders
        # escape every slash as well. Keep the field's own limit independent.
        return 144*1024
    if re.fullmatch(r"/posts/\d+/share-link",path):
        return 192*1024
    if path=="/posts" or re.fullmatch(r"/posts/\d+",path):
        return 4*((VIDEO_LIMIT+2)//3)+262144
    if path.endswith("/comments"):
        return 4*((AUDIO_LIMIT+2)//3)+16384
    return 65536


def revision_options(params):
    # No query still means an immediate read. Do not silently accept ambiguous
    # cursors, unbounded waits, or duplicate URL parameters.
    if set(params) != {"since", "wait"} or any(len(values) != 1 for values in params.values()):
        bad("请同时指定唯一的版本号与等待秒数。")
    since, wait = params["since"][0], params["wait"][0]
    if (not re.fullmatch(r"[0-9]{1,19}", since) or int(since) > 2**63 - 1
            or not re.fullmatch(r"[0-8]", wait)):
        bad("版本号无效，或等待时间超出 0 至 8 秒范围。")
    return int(since), int(wait)


class RevisionWatch:
    """One condition per database. The database, never the signal, is authoritative."""

    max_waiters = 32
    max_per_session = 4
    check_interval = 0.5

    def __init__(self):
        self.changed = threading.Condition()
        self.epoch = 0
        self.stopped = False
        self.pending = {}

    def notify(self, *, stop=False):
        with self.changed:
            self.stopped |= stop
            self.epoch += 1
            self.changed.notify_all()

    def read(self, db, token, since, wait, connection):
        def snapshot():
            # Recheck session, revision and trend visibility in one short read.
            # No transaction or SQLite snapshot spans a wait or socket operation.
            with db:
                db.execute("BEGIN")
                return api(db, "GET", "/revision", {}, {}, token)

        deadline = time.monotonic() + wait
        # Record the generation *before* the first read. A commit in the gap
        # between that read and entering wait_for() makes its predicate true.
        with self.changed:
            seen = self.epoch
        initial = snapshot()
        if not wait or initial["revision"] != since:
            return initial
        key = digest(token)
        with self.changed:
            if (sum(self.pending.values()) >= self.max_waiters
                    or self.pending.get(key, 0) >= self.max_per_session):
                raise ApiError(503, "sync_busy", "同步请求繁忙，请稍后重试。")
            self.pending[key] = self.pending.get(key, 0) + 1
        try:
            while True:
                # Also catch external SQLite writers (e.g. moderation), expiry
                # and clients that cancelled the request while in background.
                with self.changed:
                    self.changed.wait_for(lambda: seen != self.epoch or self.stopped,
                                          timeout=min(self.check_interval, deadline - time.monotonic()))
                    if self.stopped:
                        raise ConnectionAbortedError()
                    seen = self.epoch
                if select.select([connection], [], [], 0)[0] and not connection.recv(1, socket.MSG_PEEK):
                    raise ConnectionAbortedError()
                current = snapshot()
                if current != initial or time.monotonic() >= deadline:
                    return current
        finally:
            with self.changed:
                self.pending[key] -= 1
                if not self.pending[key]:
                    del self.pending[key]


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    # Peers wake together, fetch content and reconnect. Avoid the stdlib's
    # five-connection listen backlog causing a whole TCP retry per burst.
    request_queue_size = 128

    def __init__(self, address, db_path):
        self.db_path = str(db_path)
        self.attempts = defaultdict(deque)
        self.auth_lock = threading.Lock()
        self.large_requests = threading.BoundedSemaphore(3)
        self.watches = {self.db_path: RevisionWatch()}
        self.retention_day = None
        super().__init__(address, Handler)

    def server_close(self):
        for watch in self.watches.values():
            watch.notify(stop=True)
        super().server_close()

    def service_actions(self):
        # Prune at startup (in initialize) and when the server crosses a UTC date.
        day = int(time.time())//86400
        if day == self.retention_day:
            return
        try:
            with closing(connect(self.db_path)) as db:
                db.execute("PRAGMA busy_timeout=50")
                db.execute("DELETE FROM post_views WHERE day<?",(day-29,))
                public_support.purge(db)
            self.retention_day = day
        except sqlite3.OperationalError:
            pass  # retry next maintenance tick

    def check_attempt(self, address):
        # Local development guard for registration, sign-in and account recovery.
        with self.auth_lock:
            t = time.monotonic()
            attempts = self.attempts[address]
            while attempts and attempts[0] <= t - 60:
                attempts.popleft()
            if len(attempts) >= 40:
                raise ApiError(429,"try_later","操作过于频繁，请稍后再试。")
            attempts.append(t)


class Handler(BaseHTTPRequestHandler):
    server_version = "CatsDogs"
    sys_version = ""

    def setup(self):
        super().setup()
        self.connection.settimeout(15)

    def log_message(self, fmt, *args):
        # HTTP targets, bearer headers, images and user content are deliberately absent.
        pass

    def run_api(self):
        db = None
        large_slot = False
        try:
            url = urlsplit(self.path)
            if url.path.rstrip("/") in public_support.PATHS:
                public_support.serve(self, url.path.rstrip("/"))
                return
            if not url.path.startswith("/v1/"):
                if self.command in ("GET", "HEAD") and post_sharing.serve(self, url.path):
                    return
                missing()
            path = url.path[3:]
            if self.command == "POST" and path in ("/auth/login","/auth/reset","/auth/register"):
                self.server.check_attempt(self.client_address[0])
            auth = self.headers.get("Authorization","")
            token = auth[7:] if auth.startswith("Bearer ") else ""
            # Retired testing clients must never route their accounts to the live service.
            if self.headers.get("X-CatsDogs-Store") not in (None,"Production"):
                self.close_connection = True
                raise ApiError(410,"client_update_required","请更新应用后重试。")
            database = self.server.db_path
            db = connect(database)
            if self.command == "POST" and path in ("/translations", "/voice/transcribe"):
                # Retired clients can still send a recording. End the request before reading its body.
                self.close_connection = True
                current_user(db, token)
                raise ApiError(410, "device_processing_required", "请更新应用，使用设备的翻译或听写功能。")
            raw = self.headers.get("Content-Length","0")
            if not raw.isdecimal() or len(raw) > 8 or int(raw) > body_limit(path) or self.headers.get("Transfer-Encoding"):
                raise ApiError(413,"body_too_large","文件或请求过大。")
            length = int(raw)
            if self.command in ("GET", "HEAD") and path == "/revision" and url.query:
                if length:
                    self.close_connection = True
                    bad("同步请求无需正文。")
                options = parse_qs(url.query, keep_blank_values=True, strict_parsing=True, max_num_fields=2)
                since, wait = revision_options(options)
                result = self.server.watches[database].read(
                    db, token, since, wait if self.command == "GET" else 0, self.connection)
                self.send_result(200, result)
                return
            if length>65536:
                if not (self.command == "POST" and path == "/auth/register"):
                    current_user(db,token)
                large_slot = self.server.large_requests.acquire(timeout=4)
                if not large_slot:
                    raise ApiError(503,"media_busy","媒体请求繁忙，请稍后重试。")
            body = {}
            if length:
                if self.headers.get_content_type() != "application/json":
                    raise ApiError(415,"unsupported_type","请提交 JSON 数据。")
                try:
                    body = json.loads(self.rfile.read(length).decode("utf-8"))
                    if not isinstance(body,dict):
                        bad("JSON 请求格式有误。")
                except (ValueError,UnicodeError,RecursionError):
                    bad("JSON 请求格式有误。")
            query = {k:v[-1] for k,v in parse_qs(url.query,keep_blank_values=True).items()}
            head = self.command=="HEAD"
            method = "GET" if head else self.command
            prepared = prepare_request(db,method,path,body,token)
            fingerprint = request_hash(path,body) if large_slot and method in ("POST","PATCH") else None
            db.execute("BEGIN" if method=="GET" else "BEGIN IMMEDIATE")
            before = revision(db) if method != "GET" else None
            result = api(db,method,path,query,body,token,prepared,self.headers.get("Range"),head,fingerprint)
            # Login and logout can revoke a waiting session without changing
            # the feed. Views, retries and quota checks should not wake readers.
            wake = before is not None and (path.startswith("/auth/") or revision(db) != before)
            db.commit()
            if wake:
                self.server.watches[database].notify()
            self.send_result(200,result)
        except RangeError as exc:
            self.send_result(416,{"error":exc.code,"message":exc.message},{"Content-Range":f"bytes */{exc.total}"})
        except ApiError as exc:
            error = {"error":exc.code,"message":exc.message}
            if exc.attachment_index is not None:
                error["attachmentIndex"] = exc.attachment_index
            self.send_result(exc.status,error)
        except (BrokenPipeError,ConnectionResetError,ConnectionAbortedError,socket.timeout):
            pass
        except (sqlite3.OperationalError,sqlite3.DatabaseError):
            self.send_result(503,{"error":"service_unavailable","message":"服务暂时不可用，请稍后重试。"})
        except (UnicodeError,ValueError,OverflowError,RecursionError):
            self.send_result(400,{"error":"invalid_request","message":"请求格式无效。"})
        finally:
            if large_slot:
                self.server.large_requests.release()
            if db is not None:
                db.close()  # rolls back any failed transaction

    def send_result(self,status,result,extra=None):
        headers = dict(extra or {})
        if isinstance(result,MediaRange):
            mime,data = result.mime,result.data
            headers["Accept-Ranges"] = "bytes"
            headers["Content-Length"] = str(result.end-result.start+1)
            if result.partial:
                status = 206
                headers["Content-Range"] = f"bytes {result.start}-{result.end}/{result.total}"
        elif isinstance(result,tuple):
            mime,data = result
        else:
            mime = "application/json; charset=utf-8"
            data = json.dumps(result,ensure_ascii=False,separators=(",",":")).encode("utf-8")
            # Repeated authors share the same crop. Keep the existing per-row
            # format and compress large lists for clients that request gzip.
            if (self.command in ("GET","HEAD") and len(data) > 4096 and isinstance(result,dict)
                    and ("items" in result or "comments" in result)
                    and (b'"avatar":"jpeg:' in data or b'Avatar":"jpeg:' in data)):
                headers["Vary"] = "Accept-Encoding"
                if "gzip" in self.headers.get("Accept-Encoding","").lower().replace(" ","").split(","):
                    data = gzip.compress(data, compresslevel=1, mtime=0)
                    headers["Content-Encoding"] = "gzip"
        self.send_response(status)
        self.send_header("Content-Type",mime)
        headers.setdefault("Content-Length",str(len(data)))
        for name,value in headers.items():
            self.send_header(name,value)
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.end_headers()
        if self.command!="HEAD":
            self.wfile.write(data)

    do_HEAD = run_api
    do_GET = run_api
    do_POST = run_api
    do_PUT = run_api
    do_PATCH = run_api
    do_DELETE = run_api


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db",type=Path)
    parser.add_argument("--host",default="127.0.0.1")
    parser.add_argument("--port",type=int,default=8787)
    parser.add_argument("--environment",choices=["development","production"],default=os.environ.get("CATS_DOGS_ENV","development"))
    args=parser.parse_args()
    os.umask(0o077)
    scope=args.environment
    if scope not in ("development","production"): parser.error("未知服务环境。")
    if scope=="production":
        if not args.db or args.db.resolve()==DEFAULT_DB.resolve():
            parser.error("请指定独立的正式数据库。")
        if not all(public_support.contact_details()):
            parser.error("请配置运营主体 CATS_DOGS_OPERATOR 和有效的公开支持邮箱 CATS_DOGS_SUPPORT_EMAIL。")
    args.db=args.db or DEFAULT_DB
    args.db.parent.mkdir(parents=True,exist_ok=True)
    initialize(args.db,scope)
    with Server((args.host,args.port),args.db) as app:
        print(f"cats&dogs {scope} service http://{args.host}:{args.port}/v1",flush=True)
        try: app.serve_forever()
        except KeyboardInterrupt: pass


if __name__ == "__main__":
    runtime = Path(__file__).resolve().parent/".local"/"media-runtime"
    interpreter = runtime/"bin"/"python"
    if interpreter.is_file() and Path(sys.prefix).resolve()!=runtime.resolve():
        os.execv(str(interpreter),[str(interpreter),str(Path(__file__).resolve()),*sys.argv[1:]])
    main()
