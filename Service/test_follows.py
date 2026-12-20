"""Exercise the same authenticated HTTP routes as both native clients."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
import tempfile
import threading
import unittest
from urllib.parse import quote

from moderation import suspend
from server import Server
from storage import initialize, connect, now
import test_service


class ConnectionTests(unittest.TestCase):
    account = test_service.MobileServiceTests.account
    call = test_service.MobileServiceTests.call
    publish = test_service.MobileServiceTests.publish
    comment = test_service.MobileServiceTests.comment

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.database = Path(work.name) / "relationships.db"
        initialize(self.database)
        self.server = Server(("127.0.0.1",0),self.database)
        worker = threading.Thread(target=self.server.serve_forever,args=(.02,),daemon=True)
        worker.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_port}/v1"
        first,second = self.account("栗子"),self.account("蓝莓")
        self.x,self.y = first["token"],second["token"]
        self.a,self.b = first["user"]["id"],second["user"]["id"]
        self.author = "/users/"+self.a
        self.reader = "/users/"+self.b
        self.pid = self.publish(self.x,"#日落#")["id"]

    def follow(self):
        return self.call("PUT",self.author+"/follow",self.y,{"postId":self.pid})

    def pair(self):
        self.follow()
        return self.call("PUT",self.reader+"/follow",self.x,{})

    def test_home_updates_are_personal_and_independent_of_page_size(self):
        self.assertEqual(self.call("GET","/posts",self.y)["homeUpdates"], [])
        self.follow()
        post = self.publish(self.x)
        self.publish(self.x, "仅自己", visibility="private")
        mine = self.publish(self.y)
        first = self.call("GET","/posts?limit=1",self.y)
        self.assertEqual([row["id"] for row in first["items"]],[mine["id"]])
        updates = first["homeUpdates"]
        self.assertEqual([row["id"] for row in updates],[post["id"],self.pid])
        self.assertEqual(updates[0], {k:post[k] for k in ("id","authorId","authorName","createdAt")})
        self.assertEqual(self.call("GET","/posts",self.y)["homeUpdates"],updates)
        self.assertEqual(self.call("GET","/posts",self.x)["homeUpdates"],[])
        for path in ("/posts?cursor="+first["nextCursor"],"/posts?mine=1","/posts?q="+quote("日落"),
                     "/posts?topic="+quote("日落"),"/me/posts",self.author+"/posts"):
            self.assertNotIn("homeUpdates",self.call("GET",path,self.y),path)
        self.call("DELETE",self.author+"/follow",self.y)
        self.assertEqual(self.call("GET","/posts",self.y)["homeUpdates"],[])

    def test_home_updates_require_three_visible_posts_across_days_in_window(self):
        today = now()//86400
        def updates():
            return {row["id"] for row in self.call("GET","/posts",self.y)["homeUpdates"]}
        def view(post):
            self.call("PUT","/posts/"+post+"/view",self.y,{})
        second, third = self.publish(self.x)["id"], self.publish(self.x)["id"]
        view(self.pid)
        view(second)
        view(second)
        with closing(connect(self.database)) as db:
            # Two days of visits but still just two distinct publications.
            db.execute("INSERT INTO post_views VALUES(?,?,?)",(self.pid,self.b,today-29))
            self.assertFalse(updates())
            db.execute("DELETE FROM post_views WHERE day<?",(today,))
            view(third)
            self.assertFalse(updates())
            db.execute("UPDATE post_views SET day=? WHERE post=?",(today-30,self.pid))
            self.assertFalse(updates())
            db.execute("UPDATE post_views SET day=? WHERE post=?",(today-29,self.pid))
            self.assertEqual(updates(),{self.pid,second,third})
            self.follow()
            self.assertEqual(len(self.call("GET","/posts",self.y)["homeUpdates"]),3)
            self.call("DELETE",self.author+"/follow",self.y)
            self.assertEqual(updates(),{self.pid,second,third})
            db.execute("UPDATE posts SET review_status='pending' WHERE id=?",(second,))
            self.assertFalse(updates())
            db.execute("UPDATE posts SET review_status='published' WHERE id=?",(second,))
        self.call("POST","/blocks",self.x,{"userId":self.b})
        self.assertFalse(updates())

    def test_home_updates_hide_revoked_repost_sources_and_suspended_accounts(self):
        self.follow()
        original = self.publish(self.y)
        repost = self.call("POST","/posts/"+original["id"]+"/repost",self.x,{"requestId":"again"})
        def ids():
            return [row["id"] for row in self.call("GET","/posts",self.y)["homeUpdates"]]
        self.assertEqual(ids(), [repost["id"],self.pid])
        self.call("PATCH","/posts/"+original["id"],self.y,{"visibility":"private"})
        self.assertEqual(ids(), [self.pid])
        with closing(connect(self.database)) as db:
            suspend(db,int(self.a),"测试停用")
        self.assertFalse(ids())

    def test_home_updates_are_bounded_with_numeric_tiebreak(self):
        self.follow()
        with closing(connect(self.database)) as db:
            db.executemany("INSERT INTO posts(author,body,visibility,created) VALUES(?,?,'public',?)",
                           [(self.a,str(i),100 if i==0 else 10) for i in range(44)])
            db.execute("UPDATE posts SET created=1 WHERE id=?",(self.pid,))
        updates = self.call("GET","/posts?limit=1",self.y)["homeUpdates"]
        self.assertEqual([int(row["id"]) for row in updates],[2]+list(range(45,6,-1)))

    def test_both_directions_and_independent_unfollow(self):
        before = self.call("GET","/me",self.x)
        first = self.follow()
        self.assertEqual((first["followerCount"],first["followingCount"],first["isFollowing"],first["followsMe"]),(1,0,True,False))
        self.assertEqual(first["revision"],self.follow()["revision"])
        self.assertGreater(first["revision"],before["revision"])
        follower = self.call("GET","/me/followers",self.x)["items"]
        self.assertEqual(follower,[dict(name="蓝莓",id=self.b,bio="",isFollowing=False,followsMe=True)])
        self.assertEqual(self.call("GET",self.reader+"/posts",self.x)["items"],[])
        both = self.pair()
        self.assertTrue(both["isFollowing"] and both["followsMe"])
        self.assertEqual(self.call("GET",self.author+"/posts",self.y)["items"][0]["id"],self.pid)
        for t in [self.x,self.y]:
            me = self.call("GET","/me",t)
            self.assertEqual((me["followingCount"],me["followerCount"]),(1,1))
            self.assertEqual(self.call("GET","/me/following",t),self.call("GET","/me/followers",t))
        self.assertEqual(before["petAffinity"],self.call("GET","/me",self.x)["petAffinity"])
        self.assertTrue(self.call("POST","/reports",self.x,{"userId":self.b,"reason":"测试公开简介"})["id"])
        self.call("DELETE",self.author+"/follow",self.y)
        self.assertEqual(self.call("GET","/me/followers",self.x)["items"],[])
        self.assertTrue(self.call("GET",self.author,self.y)["followsMe"])
        self.call("DELETE",self.reader+"/follow",self.x)
        self.call("GET",self.author,self.y,expected=404)
        self.call("GET",self.reader+"/posts",self.x,expected=404)

    def test_private_profile_source_link_and_commenter(self):
        stranger = self.account("陌生人")["token"]
        self.call("PUT",self.reader+"/follow",self.x,{},404)
        self.call("PUT",self.author+"/follow",self.x,{"postId":self.pid},400)
        self.call("PUT",self.reader+"/follow",self.x,{"postId":self.pid},404)
        self.call("PUT",self.author+"/follow",self.y,{"postId":self.pid,"userId":self.b},400)
        self.call("GET",self.reader+"/followers",stranger,expected=404)
        self.call("GET","/me/followers?userId="+self.a,stranger,expected=400)
        self.call("GET","/me/following",expected=401)
        self.comment(self.y,self.pid)
        self.call("PUT",self.reader+"/follow",self.x,{"postId":self.pid})
        link=self.call("POST","/me/profile-link",self.y,{})["token"]
        self.call("PUT",self.author+"/follow",stranger,{"profileToken":link},404)
        self.call("PUT",self.reader+"/follow",stranger,{"profileToken":link})
        self.call("DELETE","/me/profile-link",self.y)
        self.call("GET","/profiles/"+link,stranger,expected=404)
        self.assertEqual(self.call("GET",self.reader,stranger)["followerCount"],2)
        self.call("DELETE",self.reader+"/follow",stranger)
        self.call("PUT",self.reader+"/follow",stranger,{"profileToken":link},404)

    def test_block_severs_both_and_does_not_restore_on_unblock(self):
        self.pair()
        self.call("POST","/blocks",self.x,{"userId":self.b})
        self.call("POST","/blocks",self.x,{"userId":self.b})
        self.assertEqual(self.call("GET","/blocks",self.x)["items"],[{"id":self.b,"name":"蓝莓"}])
        self.assertEqual(self.call("GET","/blocks",self.y)["items"],[])
        for t in (self.x,self.y):
            for path in ["following","followers"]:
                self.assertEqual(self.call("GET","/me/"+path,t)["items"],[])
            self.assertEqual(self.call("GET","/me",t)["followerCount"],0)
        self.call("GET",self.author,self.y,expected=404)
        self.call("PUT",self.author+"/follow",self.y,{"postId":self.pid},404)
        self.call("DELETE","/blocks/"+self.b,self.x)
        self.assertEqual(self.call("GET","/blocks",self.x)["items"],[])
        self.assertEqual(self.call("GET","/me/followers",self.x)["items"],[])
        self.call("GET",self.reader,self.x,expected=404)

    def test_concurrent_follow_and_account_deletion(self):
        with ThreadPoolExecutor(4) as pool:
            revisions=list(pool.map(lambda _:self.follow()["revision"],range(6)))
        self.assertEqual(len(set(revisions)),1)
        self.pair()
        self.call("DELETE","/me",self.y,{"password":"local_pass1234"})
        self.assertEqual(self.call("GET","/me",self.x)["followingCount"],0)
        with closing(connect(self.database)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM follows").fetchone()[0],0)
            self.assertFalse(db.execute("PRAGMA foreign_key_check").fetchall())

    def test_suspension_hides_account_and_relationship(self):
        self.pair()
        with closing(connect(self.database)) as db:
            suspend(db,int(self.b),"测试停用")
        self.call("GET",self.reader,self.x,expected=404)
        self.assertEqual(self.call("GET","/me/followers",self.x)["items"],[])
        self.assertEqual(self.call("GET","/me",self.x)["followingCount"],0)
        self.call("PUT",self.reader+"/follow",self.x,{},404)

    def test_query_unicode_casefold_pagination_and_privacy(self):
        self.pair()
        with closing(connect(self.database)) as db:
            db.execute("BEGIN")
            for i in range(104):
                uid=db.execute("INSERT INTO users(email,name,password,recovery) VALUES(?,?,?,?)",
                    (str(i)+"@example.test", "ＭＯＣＨＡ" if i==102 else f"阿梅{i}","x","y")).lastrowid
                db.execute("INSERT INTO follows VALUES(?,?,?)",(self.a,uid,i))
            db.commit()
        path = "/me/following"
        first = self.call("GET",path+"?limit=100",self.x)
        last = self.call("GET",path+"?limit=100&cursor="+first["nextCursor"],self.x)
        self.assertEqual(len({r["id"] for r in first["items"]+last["items"]}),105)
        self.assertIsNone(last["nextCursor"])
        self.assertEqual(self.call("GET",path+"?q=mocha",self.x)["items"][0]["name"],"ＭＯＣＨＡ")
        self.assertEqual(self.call("GET",path+"?q="+quote("蓝"),self.x)["items"][0]["id"],self.b)
        self.assertEqual(self.call("GET",path+"?q=%25",self.x)["items"],[])
        self.call("GET",path+"?limit=101",self.x,expected=400)
        self.call("GET",path+"?cursor=n",self.x,expected=400)
