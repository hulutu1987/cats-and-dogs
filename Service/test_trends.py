"""Exercise the server's ranking clock with disposable databases only."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import trends
from storage import connect, initialize


TICK = 1_800_000_000  # UTC 10-minute boundary


class TrendTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)/"topics.sqlite"
        initialize(self.path)
        self.db = connect(self.path)
        self.addCleanup(self.db.close)
        self.db.executemany("INSERT INTO users(id,name,email,password,recovery) VALUES(?,?,?,'x','y')",
                            [(n, str(n), f"{n}@example.test") for n in range(1,11)])

    def post(self, text, author=1, original=None, created=TICK):
        post = self.db.execute("""INSERT INTO posts(author,body,visibility,created,original)
                                  VALUES(?,?,'public',?,?)""",(author,text,created,original)).lastrowid
        trends.index_post(self.db,post,text)
        return post

    def comment(self, post, actor, parent=None):
        return self.db.execute("INSERT INTO comments(post,author,created,parent,body) VALUES(?,?,?,?,'回复')",
                               (post,actor,TICK,parent)).lastrowid

    def vote(self, post, actor, value):
        self.db.execute("""INSERT INTO post_votes(target,user_id,value) VALUES(?,?,?)
                           ON CONFLICT(target,user_id) DO UPDATE SET value=excluded.value""",(post,actor,value))

    def hot(self, viewer=10, at=TICK):
        with patch("trends.now",return_value=at):
            return trends.rankings(self.db,viewer)

    def test_private_suggestion_order_and_unmodified_heat(self):
        headline = self.post("#头条#")
        for actor in (2,3,4):
            self.vote(headline,actor,1)
        read = self.post("#阅读#")
        cat = self.post("#猫咪#")
        dog = self.post("#小狗#")
        replied = self.post("#回复#")
        for index in range(7):
            self.post(f"#风光{index}#")
        self.db.execute("INSERT INTO post_views VALUES(?,?,?)",(read,8,TICK//86400))
        self.vote(cat,9,1)
        self.vote(dog,7,-1)
        self.comment(replied,6)
        self.post("#作者#",author=5)
        public = self.hot()
        self.assertEqual(public["items"][0]["topic"],"头条")
        self.assertEqual(public["searchSuggestions"],public["items"][:8])
        for viewer, preferred in ((8,"阅读"),(9,"猫咪"),(7,"小狗"),(6,"回复"),(5,"作者"),(8,"阅读")):
            answer = self.hot(viewer)
            self.assertEqual(answer["items"],public["items"])
            picks = answer["searchSuggestions"]
            self.assertEqual(picks[0]["topic"],preferred)
            self.assertEqual(len(picks),8)
            self.assertEqual(len({row["topic"] for row in picks}),8)
            self.assertTrue(all(entry in public["items"] for entry in picks))
            picks[0]["score"] = -1
            self.assertEqual(answer["items"],public["items"])
        self.assertEqual(self.hot(),public)

    def test_per_post_signals_deduplication_and_frozen_follow_edges(self):
        a = self.post("#甲#",author=1)
        self.post("#乙#",author=2)
        self.post("#乙#",author=2)
        self.comment(a,8)
        self.comment(a,8)
        self.db.execute("INSERT INTO post_views VALUES(?,?,?)",(a,8,TICK//86400))
        self.db.execute("INSERT INTO follows VALUES(8,1,?)",(TICK,))
        self.db.execute("INSERT INTO follows VALUES(8,2,?)",(TICK,))
        self.hot()
        self.db.execute("DELETE FROM follows WHERE follower=8 AND followed=2")
        self.db.execute("INSERT INTO follows VALUES(9,2,?)",(TICK,))
        self.post("#乙#",author=2)
        # The strongest action per post is used. A tie retains public rank.
        first = self.hot(8,TICK+590)
        self.assertEqual(first["searchSuggestions"],first["items"])
        self.assertEqual(first["items"][0]["topic"],"甲")
        self.assertEqual(self.hot(9,TICK+599)["searchSuggestions"],first["items"])
        self.assertEqual(self.hot(9,TICK+600)["searchSuggestions"][0]["topic"],"乙")
        self.assertEqual(self.hot(8,TICK+600)["searchSuggestions"][0]["topic"],"甲")
        # A single vote is stronger than repeated views and comments on a post.
        self.vote(self.post("#丙#",author=3),8,-1)
        self.assertEqual(self.hot(8,TICK+1200)["searchSuggestions"][0]["topic"],"丙")

    def test_private_pending_and_revoked_topics_never_suggested(self):
        hidden = self.post("#私密#",author=10)
        pending = self.post("#待审#",author=10)
        self.db.execute("UPDATE posts SET visibility='private' WHERE id=?",(hidden,))
        self.db.execute("UPDATE posts SET review_status='pending' WHERE id=?",(pending,))
        origin = self.post("#山海#",author=1)
        self.post("#周末#",author=10,original=origin)
        self.vote(origin,10,-1)
        self.assertEqual({r["topic"] for r in self.hot()["searchSuggestions"]},{"山海","周末"})
        self.db.execute("INSERT INTO blocks VALUES(1,10)")
        self.assertEqual(self.hot()["searchSuggestions"],[])
        self.assertIn("山海",{r["topic"] for r in self.hot(9)["searchSuggestions"]})
        self.db.execute("DELETE FROM blocks")
        self.db.execute("UPDATE posts SET visibility='private' WHERE id=?",(origin,))
        self.assertEqual(self.hot()["searchSuggestions"],[])

    def test_single_server_clock_for_readers_and_stable_snapshot(self):
        pid = self.post("#晨光#")
        self.vote(pid,2,1)
        # A filtered audience that has never read the list must get the same
        # sample, even after another reader's reaction or a new post.
        self.db.execute("INSERT INTO blocks VALUES(9,8)")
        start = self.hot(at=TICK+380)
        self.assertEqual(start["updatedAt"],TICK+380)
        self.assertEqual(start["nextRefreshAt"],TICK+600)
        self.vote(pid,2,-1)
        self.comment(pid,3)
        self.db.execute("INSERT INTO post_views VALUES(?,?,?)",(pid,4,TICK//86400))
        extra = self.post("#夜景#")
        self.db.execute("UPDATE posts SET review_status='published' WHERE id=?",(extra,))
        for viewer in (10,9):
            self.assertEqual(self.hot(viewer,TICK+599), start | {"serverTime":TICK+599})
        after = self.hot(at=TICK+600)
        self.assertEqual(after["nextRefreshAt"],TICK+1200)
        self.assertEqual([i["topic"] for i in after["items"]],["晨光","夜景"])
        self.assertEqual(after["items"][0]["score"],2+6+3+1)
        self.assertEqual(after["cats"],[])
        self.assertEqual(after["dogs"][0]["dogLikes"],1)
        # No response can mutate a later request's copy of the cached result.
        after["dogs"].clear()
        self.assertTrue(self.hot(at=TICK+601)["dogs"])

    def test_dedup_and_relative_support(self):
        source = self.post("#小巷# #小巷#")
        more = self.post("#小巷#")
        copy = self.post("#小巷#",author=2,original=source)
        first = self.post("#山林#")
        second = self.post("#渡口#")
        self.vote(source,1,1)
        self.vote(copy,1,-1)
        for pid in (source,more,copy):
            self.vote(pid,3,1)
            self.comment(pid,3)
            self.comment(pid,3)
            self.db.executemany("INSERT INTO post_views VALUES(?,?,?)",
                                [(pid,3,TICK//86400-d) for d in (0,1)])
        self.vote(more,3,-1)
        self.vote(first,4,1)
        self.vote(second,4,-1)
        rows = self.hot()
        self.assertEqual(rows["items"][0],dict(topic="小巷",postCount=3,catLikes=2,dogLikes=1,score=10))
        # One reader can support both sides, but cannot inflate either score
        # by voting on many copies. A single-sided topic has a stronger tilt.
        self.assertEqual([(x["topic"],x["score"]) for x in rows["cats"]],[("山林",10),("小巷",8)])
        self.assertEqual([(x["topic"],x["score"]) for x in rows["dogs"]],[("渡口",10),("小巷",8)])

    def test_immediate_revocation_and_reindex(self):
        origin = self.post("#日落#")
        copy = self.post("#滨江#",author=2,original=origin)
        self.vote(copy,3,-1)
        self.assertEqual(len(self.hot()["dogs"]),2)
        for field,value in (("visibility","private"),("review_status","pending")):
            self.db.execute(f"UPDATE posts SET {field}=? WHERE id=?",(value,origin))
            for board in ("items","cats","dogs"):
                self.assertEqual(self.hot(viewer=1)[board],[])
            self.db.execute("UPDATE posts SET visibility='public',review_status='published' WHERE id=?",(origin,))
            self.assertEqual(len(self.hot()["dogs"]),2)
        self.db.execute("DELETE FROM post_topics WHERE post=?",(origin,))
        trends.index_post(self.db,origin,"#霞光#")
        self.assertEqual({i["topic"] for i in self.hot()["items"]},{"霞光","滨江"})
        self.db.execute("DELETE FROM posts WHERE id=?",(origin,))
        self.assertFalse(self.hot()["items"])

    def test_blocks_suspension_and_invisible_comment_chain(self):
        pid = self.post("#江边#")
        root = self.comment(pid,3)
        self.comment(pid,4,root)
        self.vote(pid,2,1)
        self.assertEqual(self.hot()["items"][0]["score"],14)
        self.db.execute("INSERT INTO blocks VALUES(3,9)")
        self.assertEqual(self.hot(9)["items"][0]["score"],8)
        self.assertEqual(self.hot()["items"][0]["score"],14)
        self.db.execute("UPDATE comments SET review_status='pending' WHERE id=?",(root,))
        self.assertEqual(self.hot(3)["items"][0]["score"],8)
        self.db.execute("INSERT INTO blocks VALUES(1,2)")
        self.assertFalse(self.hot()["cats"])
        self.db.execute("DELETE FROM blocks WHERE target=2")
        self.assertTrue(self.hot()["cats"])
        self.db.execute("INSERT INTO suspensions VALUES(2,?)",(TICK,))
        self.assertFalse(self.hot()["cats"])
        self.db.execute("INSERT INTO blocks VALUES(9,1)")
        self.assertFalse(self.hot(9)["items"])
        self.assertTrue(self.hot()["items"])

    def test_short_and_article_boards_include_untagged_and_exclude_reposts(self):
        pid = self.post("首行\n正文")
        second = self.post("!"*34,created=TICK-5)
        self.post("转发",author=6,original=pid)
        article = self.post("文章正文",author=7)
        self.db.execute("UPDATE posts SET kind='long',article_title='标题',article_lead='导语' WHERE id=?", (article,))
        self.vote(pid,1,-1)
        self.vote(pid,2,1)
        self.comment(pid,2)
        self.vote(pid,3,-1)
        self.comment(pid,4)
        self.db.execute("INSERT INTO post_views VALUES(?,?,?)",(pid,4,TICK//86400))
        for field in ("visibility='private'","review_status='pending'"):
            self.db.execute("UPDATE posts SET "+field+" WHERE id=?",(self.post("不应出现"),))
        lists = self.hot()
        self.assertEqual([x["postId"] for x in lists["shortPosts"]],[str(pid),str(second)])
        self.assertEqual(lists["shortPosts"][0],{"postId":str(pid),"authorName":"1","title":"首行",
                         "score":17,"catLikes":1,"dogLikes":1})
        self.assertEqual(lists["shortPosts"][1]["title"],"!"*32+"…")
        self.assertEqual([x["title"] for x in lists["longPosts"]],["标题"])
        self.vote(second,9,1)
        self.assertEqual(self.hot(at=TICK+599)["shortPosts"],lists["shortPosts"])
        self.assertEqual(self.hot(at=TICK+600)["shortPosts"][1]["score"],8)
        self.db.execute("INSERT INTO blocks VALUES(10,7)")
        self.assertFalse(self.hot()["longPosts"])
        self.db.execute("UPDATE users SET name='新昵称' WHERE id=1")
        self.assertEqual(self.hot()["shortPosts"][0]["authorName"],"新昵称")

    def test_top_thirty_independent_per_board_and_window(self):
        self.post("#过期#",created=TICK-trends.WINDOW-1)
        self.post("#边界#",created=TICK-trends.WINDOW)
        self.assertEqual([x["topic"] for x in self.hot()["items"]],["边界"])
        for i in range(34):
            pid = self.post(f"#Cat{i:02}#")
            self.vote(pid,2,1)
            self.vote(pid,3,1)
        self.vote(self.post("#Dog#"),2,-1)
        self.assertEqual(self.hot(at=TICK+1)["items"],[])
        after = self.hot(at=TICK+600)
        self.assertEqual(len(after["items"]),30)
        self.assertEqual(len(after["cats"]),30)
        self.assertEqual([r["topic"] for r in after["dogs"]],["Dog"])
        self.assertEqual(after["items"][0]["topic"],"Cat00")
        self.assertEqual(after["cats"][-1]["topic"],"Cat29")

    def test_parallel_read_only_reconnect_and_clock_recovery(self):
        pid = self.post("#清泉#")
        self.vote(pid,2,1)
        def read(_):
            with closing(connect(self.path)) as db:
                db.execute("PRAGMA query_only=ON")
                db.execute("BEGIN")
                return trends.rankings(db,10)
        # A writer holds the SQLite reservation. First read and later reads
        # must never write a cache or try to upgrade their transaction.
        self.db.execute("BEGIN IMMEDIATE")
        self.vote(pid,2,-1)
        with patch("trends.now",return_value=TICK+36), ThreadPoolExecutor(max_workers=6) as workers:
            answers = list(workers.map(read,range(12)))
        self.assertTrue(all(row==answers[0] and row["cats"] for row in answers))
        self.db.commit()
        initialize(self.path)
        self.assertTrue(self.hot(at=TICK+40)["cats"])
        # A cold service can rebuild on demand, without durable private snapshots.
        with patch.object(trends,"_samples",trends.OrderedDict()):
            self.assertTrue(self.hot(at=TICK+40)["dogs"])
            self.vote(pid,2,1)
            self.assertTrue(self.hot(at=TICK-1)["cats"])

    def test_isolation_even_if_a_database_path_is_reused(self):
        self.post("#独立#")
        self.assertTrue(self.hot()["items"])
        self.db.close()
        self.path.unlink()
        initialize(self.path)
        with closing(connect(self.path)) as db, patch("trends.now",return_value=TICK):
            self.assertEqual(trends.rankings(db,10)["items"],[])


if __name__ == "__main__":
    unittest.main()
