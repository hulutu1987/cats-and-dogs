"""Search behavior on an isolated, unprivileged, request-local database."""
from pathlib import Path
import tempfile
import unittest

import api
import post_search
from storage import ApiError, connect, digest, initialize, now
from trends import index_post


class MatchingTests(unittest.TestCase):
    def test_normalization_and_word_boundaries(self):
        self.assertTrue(post_search.matcher("＃ＣＡＦÉ　摄影＃")("摄影小组", "CaFe\u0301"))
        self.assertTrue(post_search.matcher("CAT")("c ＃ a t"))
        self.assertTrue(post_search.matcher("山海 暮色")("暮色", "山与海"))
        self.assertFalse(post_search.matcher("山海")("山", "海"))
        self.assertFalse(post_search.matcher("山海 薄雾")("山海", "暮色"))
        self.assertFalse(post_search.matcher("＃ #")("任意文本"))
        self.assertFalse(post_search.matcher("_")("没有下划线"))
        self.assertFalse(post_search.matcher("%")("百分号"))

    def test_two_skips_per_word_and_one_typo_for_longer_words(self):
        for word, text in (("山海", "山连着海"), ("山海湾", "山与海的湾"),
                           ("abcd", "xxbcd"), ("cats", "cats!"), ("cats", "kats"),
                           ("orchard", "orchrd"), ("花园散步", "花圆散步"),
                           ("🐱🐶", "🐱春天🐶"), ("cattle", "cattlle")):
            with self.subTest(word=word, text=text):
                self.assertTrue(post_search.matcher(word)(text))
        for word, text in (("山海", "山遥望着海"), ("山海湾", "山与海面的湾"),
                           ("cat", "bat"), ("cats", "kits"), ("orchard", "oxchaxd")):
            with self.subTest(word=word, text=text):
                self.assertFalse(post_search.matcher(word)(text))


class PostSearchTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "search.sqlite"
        initialize(self.path)
        self.db = connect(self.path)
        self.addCleanup(self.db.close)
        for i, name in enumerate(("青山", "雪松", "浪花", "读者"), 1):
            self.db.execute("INSERT INTO users(id,name,email,password,recovery) VALUES(?,?,?,'x','y')",
                            (i, name, f"{i}@example.test"))
            self.db.execute("INSERT INTO sessions VALUES(?,?,'phone',?)", (digest(str(i)), i, now()+3600))

    def post(self, text, author=1, original=None, visibility="public"):
        row = self.db.execute("INSERT INTO posts(body,author,visibility,original,created) VALUES(?,?,?,?,?)",
                              (text, author, visibility, original, now()))
        index_post(self.db, row.lastrowid, text)
        return str(row.lastrowid)

    def page(self, q, viewer=4, **params):
        return api.api(self.db, "GET", "/posts", dict(q=q, **params), {}, str(viewer))

    def ids(self, *args, **kwargs):
        return [post["id"] for post in self.page(*args, **kwargs)["items"]]

    def test_match_before_cursor_filter_including_repost_fields(self):
        origin = self.post("春天的海岸 #风光#")
        self.db.execute("UPDATE posts SET kind='long',article_title='海边日记',article_lead='Sunrise' WHERE id=?",
                        (origin,))
        self.post("无关")
        repost = self.post("我也想去", 2, origin)
        self.post("无关", 2)
        self.assertEqual(self.ids("＃海岸　ＳＵＮＲＳＥ 日记 青山"), [repost, origin])
        self.assertEqual(self.ids("想去 青山 雪松", 2, mine="1"), [repost])
        self.assertEqual(self.ids("想去 青山 雪松", 4, mine="1"), [])
        first = self.page("海岸", topic="风光", limit="1")
        self.assertEqual([p["id"] for p in first["items"]], [repost])
        self.assertEqual(first["nextCursor"], repost)
        second = self.page("海岸", topic="风光", limit="1", cursor=first["nextCursor"])
        self.assertEqual([p["id"] for p in second["items"]], [origin])
        self.assertIsNone(second["nextCursor"])

    def test_permissions_wildcards_and_independent_queries(self):
        origin = self.post("山与海")
        repost = self.post("珍藏", 2, origin)
        own = self.post("山间的海", 4, visibility="private")
        self.post("山海", 3, visibility="private")
        pending = self.post("山海", 3)
        self.db.execute("UPDATE posts SET review_status='pending' WHERE id=?", (pending,))
        self.assertEqual(self.ids("山海"), [own, repost, origin])
        self.db.execute("INSERT INTO blocks VALUES(1,4)")
        self.assertEqual(self.ids("山海"), [own])
        self.assertEqual(self.ids("珍藏"), [])
        self.assertEqual(self.ids("山海", 2), [repost, origin])
        self.db.execute("UPDATE posts SET visibility='private' WHERE id=?", (origin,))
        self.assertEqual(self.ids("珍藏", 2), [])
        self.db.execute("PRAGMA query_only=ON")
        self.assertEqual(self.ids("%"), [])
        self.assertEqual(self.ids("＃"), [])
        with self.assertRaises(ApiError) as failure:
            self.page("a" * 121)
        self.assertEqual(failure.exception.status, 400)


if __name__ == "__main__":
    unittest.main()
