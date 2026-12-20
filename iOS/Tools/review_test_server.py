#!/usr/bin/env python3
"""Run native review tests against a disposable loopback service with narrowly matched sample media."""
import argparse
from contextlib import closing
import hashlib
import os
from pathlib import Path
import re
import signal
import sys
import tempfile
from urllib.parse import urlsplit


IOS = Path(__file__).resolve().parents[1]
SERVICE = IOS.parent / "Service"
sys.path.insert(0, str(SERVICE))
from media_privacy import distributable
from moderation import queue_item, review
from server import Handler, Server
from storage import connect, initialize


COAST = IOS / "CatsAndDogs/Assets.xcassets/art_coast.imageset/art_coast.png"
TOPICS = ("#海岸手记", "#海边社区")
# The expected text is exact, including punctuation; an empty picker caption remains pending.
COMMUNITY = (
    ("coast.mp4", "video/mp4", tuple(topic + " 海面上掠过一道光。" for topic in TOPICS) + ("海岸 · 短片",)),
    ("narration.m4a", "audio/mp4", ("The sun is shining today. Let us take a walk by the sea.", "海边朗读")),
)
SOURCES = {"image": ("images", "post"), "video": ("video_posts", "post"), "voice": ("voice_comments", "comment")}


def sample_hashes(directory):
    # Build once from the distributed copy, just as the normal upload path does.
    artwork = distributable(COAST.read_bytes(), "image/png")
    coast_hash = len(artwork), hashlib.sha256(artwork).digest()
    expected = {
        ("post", caption, "image/png"): coast_hash
        for caption in ("沿海岸散步", "海岸写生：浅滩上的一抹晴蓝。")
    }
    expected["post", "海风从窗边经过\n早班渡轮上，一只小猫在等太阳升起。\n沿海岸散步", "image/png"] = coast_hash
    for topic in TOPICS:
        expected["post", topic + " 海边的午后。", "image/png"] = coast_hash
    if directory is None:
        return expected
    if not directory.is_dir():
        raise ValueError("指定的社区样例目录不存在。")
    present = [entry for entry in COMMUNITY if (directory / entry[0]).is_file()]
    if not present:
        raise ValueError("社区审核样例目录中需要包含 coast.mp4 或 narration.m4a。")
    for name, mime, captions in present:
        clean = distributable((directory / name).read_bytes(), mime)
        kind = "comment" if mime.startswith("audio/") else "post"
        fixture_hash = len(clean), hashlib.sha256(clean).digest()
        for caption in captions:
            expected[kind, caption, mime] = fixture_hash
    return expected


class ReviewFixtureHandler(Handler):
    def send_result(self, status, result, extra=None):
        if self.command == "POST" and status == 200 and isinstance(result, dict) and result.get("moderationStatus") == "pending":
            path = urlsplit(self.path).path
            if path == "/v1/posts":
                self.review_sample("post", result)
            elif re.fullmatch(r"/v1/posts/[1-9][0-9]*/comments", path):
                self.review_sample("comment", result)
        super().send_result(status, result, extra)

    def review_sample(self, kind, result):
        # Read the persisted row after the real publication transaction commits.
        # A different caption skips SQLite entirely. Retries never reread previously checked large blobs.
        caption = result["text"]
        if result.get("articleTitle"):
            caption = "\n".join([result["articleTitle"], result["articleLead"], caption])
        if (kind, caption) not in self.server.sample_captions:
            return
        identity = int(result["id"])
        with closing(connect(self.server.db_path)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            try:
                row = queue_item(db, kind, identity)
            except ValueError:
                return  # concurrently deleted, withdrawn or already decided
            if kind == "post" and db.execute("SELECT version FROM posts WHERE id=?", (identity,)).fetchone()[0] != 1:
                return
            if row["media"] == "attachments":
                if db.execute("SELECT count(*) FROM post_attachments WHERE post=?", (identity,)).fetchone()[0] != 1:
                    return
                table, key = "post_attachments", "post"
            else:
                table, key = SOURCES[row["media"]]
            item = db.execute(f"SELECT mime,length(data) FROM {table} WHERE {key}=?", (identity,)).fetchone()
            if item is None:
                return
            target = self.server.samples.get((kind, row["body"], item[0]))
            if target is None or target[0] != item[1]:
                return
            fresh = db.execute("INSERT OR IGNORE INTO native_fixture_checks VALUES(?,?)", (kind, identity)).rowcount
            if not fresh:
                return
            attachment = db.execute(f"SELECT data FROM {table} WHERE {key}=?", (identity,)).fetchone()
            if hashlib.sha256(attachment[0]).digest() == target[1]:
                review(db, kind, identity, "approve", "正文及媒体内容与此隔离测试配置的固定样例一致。")
                result["moderationStatus"] = "published"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=18887, help="Loopback TCP port (0 selects an available port).")
    parser.add_argument("--community-fixtures", type=Path, help="Optional directory with the native community test samples.")
    args = parser.parse_args()
    if not 0 <= args.port <= 65535:
        parser.error("端口须在 0 至 65535 之间。")
    try:
        samples = sample_hashes(args.community_fixtures)
    except (OSError, ValueError, RuntimeError) as exc:
        parser.error(str(exc))
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="catsdogs-native-review-") as folder:
        database = Path(folder) / "development.sqlite3"
        initialize(database, "development")
        with closing(connect(database)) as db:
            db.execute("CREATE TABLE native_fixture_checks(kind TEXT, target INTEGER, PRIMARY KEY(kind,target))")
        with Server(("127.0.0.1", args.port), database) as server:
            server.RequestHandlerClass = ReviewFixtureHandler
            server.daemon_threads = False
            server.samples = samples
            server.sample_captions = {(kind, caption) for kind, caption, _ in samples}
            signal.signal(signal.SIGTERM, signal.default_int_handler)
            print(f"Native review test service http://127.0.0.1:{server.server_port}/v1", flush=True)
            try:
                server.serve_forever()
            except KeyboardInterrupt:
                pass


if __name__ == "__main__":
    main()
