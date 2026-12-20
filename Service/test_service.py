"""Exercise real HTTP routes against an isolated fresh DB; standard library only."""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import io
import wave
import random
import shutil
import sqlite3
import stat
import struct
import subprocess
import sys
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
import zlib
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from urllib.parse import quote, urlencode
from uuid import uuid4

from moderate import resolve_report
from moderation import review, suspend, work_queue
from previews import Image
from push_worker import deliver_one
from server import Server
from storage import connect, initialize, now


PIXEL = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4X8AAAAPhAXAfmYeCAAAAAElFTkSuQmCC"


class MobileServiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.directory = tempfile.TemporaryDirectory()
        cls.database = Path(cls.directory.name)/"test.sqlite3"
        initialize(cls.database)
        cls.server = Server(("127.0.0.1",0),cls.database)
        cls.thread = threading.Thread(target=cls.server.serve_forever,daemon=True)
        cls.thread.start()
        cls.base = f"http://127.0.0.1:{cls.server.server_port}/v1"

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join()
        cls.directory.cleanup()

    def setUp(self):
        # Each independent scenario represents its own development client population.
        with self.server.auth_lock:
            self.server.attempts.clear()

    def call(self,method,path,token="",body=None,expected=200):
        headers = {"Content-Type":"application/json"}
        if token:
            headers["Authorization"] = "Bearer "+token
        req = Request(self.base+path,method=method,headers=headers,
                      data=None if body is None else json.dumps(body,ensure_ascii=False).encode())
        try:
            media_request = body and any(field in body for field in ("attachments", "imageBase64", "videoBase64", "audioBase64"))
            response = urlopen(req,timeout=120 if media_request else 10)
        except HTTPError as exc:
            response = exc
        with response:
            raw = response.read()
            self.assertEqual(response.status,expected,raw[:500])
            return json.loads(raw) if response.headers.get_content_type()=="application/json" else raw

    def account(self,name):
        email = f"{uuid4().hex}@example.test"
        return self.call("POST","/auth/register",body={"name":name,"email":email,"password":"local_pass1234"})

    def publish(self,token,text="周末散步",**extras):
        return self.call("POST","/posts",token,{"text":text,"visibility":"public","requestId":uuid4().hex,**extras})

    def review_fixture(self,kind,identity,action="approve"):
        with connect(self.database) as db:
            db.execute("BEGIN IMMEDIATE")
            version = db.execute("SELECT version FROM posts WHERE id=?",(identity,)).fetchone()[0] if kind=="post" else None
            review(db,kind,int(identity),action,"测试人员已核对固定素材。",version)

    def comment(self,token,post,body="楼下的海棠开了",parent=None):
        return self.call("POST",f"/posts/{post}/comments",token,{"text":body,"parentId":parent,"requestId":uuid4().hex})

    def test_01_two_accounts_exactly_once_and_withdrawal(self):
        a,b = self.account("林间"),self.account("杉")
        x,y = a["token"],b["token"]
        # Simulate a lost write receipt with simultaneous identical retries.
        body = {"requestId":"post-retry","visibility":"public","text":"窗边","imageBase64":PIXEL}
        with ThreadPoolExecutor(4) as pool:
            posts = list(pool.map(lambda _:self.call("POST","/posts",x,body),range(4)))
        self.assertEqual(len({p["id"] for p in posts}),1)
        post = posts[0]["id"]
        self.review_fixture("post",post)
        self.assertEqual(self.call("GET",posts[0]["imagePath"][3:],y),base64.b64decode(PIXEL))
        self.call("POST","/posts",x,{**body,"text":"不同内容"},409)
        key = {"requestId":"comment-retry","text":"雨后真美"}
        c = self.call("POST",f"/posts/{post}/comments",y,key)
        self.assertEqual(c,self.call("POST",f"/posts/{post}/comments",y,key))
        notice = self.call("GET","/notifications",x)["items"][0]
        self.assertEqual((notice["postId"],notice["commentId"]),(post,c["id"]))
        detail = f"/posts/{post}/comments/{c['id']}"
        self.assertEqual(self.call("GET",detail,x)["text"],"雨后真美")
        self.call("POST",f"/notifications/{notice['id']}/read",x,{})
        self.assertTrue(self.call("GET","/notifications",x)["items"][0]["read"])
        reply = self.comment(x,post,parent=c["id"])
        self.assertEqual(self.call("GET","/notifications",y)["items"][0]["commentId"],reply["id"])
        self.assertEqual(self.call("PUT",detail+"/reaction",x,{"value":1})["likes"],1)
        self.assertEqual(self.call("PUT",detail+"/reaction",x,{"value":1})["likes"],1)
        repost = self.call("POST",f"/posts/{post}/repost",y,{"requestId":"repost"})
        self.assertEqual(repost["originalId"],post)
        oldRev = self.call("GET","/revision",y)["revision"]
        self.call("PATCH",f"/posts/{post}",x,{"visibility":"private"})
        self.assertGreater(self.call("GET","/revision",y)["revision"],oldRev)
        for path in (f"/posts/{post}",detail,f"/posts/{repost['id']}",posts[0]["imagePath"][3:],repost["imagePath"][3:]):
            self.call("GET",path,y,expected=404)
        self.call("POST",f"/posts/{post}/repost",x,{"requestId":"private"},403)
        self.call("DELETE",f"/posts/{post}",x)
        self.call("GET",f"/posts/{repost['id']}",x,expected=404)
        self.call("POST","/posts",x,body,404)
        self.assertEqual(self.call("GET","/notifications",y)["items"],[])
        with connect(self.database) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM images WHERE post=?",(post,)).fetchone()[0],0)

    def test_02_block_graph_comments_reposts_profile_and_media(self):
        a,b,c = (self.account(n) for n in ("柳","岚","舟"))
        x,y,z = a["token"],b["token"],c["token"]
        p = self.publish(x,imageBase64=PIXEL)
        self.review_fixture("post",p["id"])
        pid,aid,bid = p["id"],a["user"]["id"],b["user"]["id"]
        bc = self.comment(y,pid)
        cc = self.comment(z,pid,parent=bc["id"])
        rp = self.call("POST",f"/posts/{pid}/repost",z,{"requestId":"src"})
        self.assertEqual(self.call("GET",f"/users/{bid}?postId={pid}",x)["name"],"岚")
        self.call("POST","/blocks",x,{"userId":bid})
        self.assertEqual(self.call("GET","/blocks",x)["items"],[{"id":bid,"name":"岚"}])
        for path in (f"/posts/{pid}",f"/posts/{rp['id']}",rp["imagePath"][3:],f"/users/{aid}?postId={pid}"):
            self.call("GET",path,y,expected=404)
        self.call("GET",f"/users/{bid}?postId={pid}",x,expected=404)
        self.call("GET",f"/posts/{pid}/comments/{cc['id']}",x,expected=404)
        self.assertEqual(self.call("GET",f"/posts/{pid}/comments",x)["items"],[])
        self.assertEqual(self.call("GET",f"/posts/{pid}",x)["commentCount"],0)
        self.assertEqual(self.call("GET",f"/posts/{pid}",z)["commentCount"],2)
        self.assertTrue(all(n["actorName"]!="岚" for n in self.call("GET","/notifications",x)["items"]))
        self.call("DELETE",f"/blocks/{bid}",x)
        self.assertEqual(self.call("GET",f"/posts/{pid}",y)["id"],pid)

    def test_03_retired_wardrobe_and_wallet_routes(self):
        a,b = self.account("叶"),self.account("花")
        x,y = a["token"],b["token"]
        pid = self.publish(x)["id"]
        url = f"/users/{a['user']['id']}?postId={pid}"
        self.assertNotIn("wardrobe",a["user"])
        self.assertNotIn("balance",a["user"])
        for method,route in (("GET","/me/shop"),("POST","/me/shop/purchases"),
                             ("GET","/me/shop/purchases"),("PUT","/me/wardrobe"),("PATCH","/me/wardrobe")):
            self.call(method,route,x,None if method=="GET" else {"slot":"top","variant":2},404)
        public=self.call("GET",url,y)
        self.assertFalse({"wardrobe","balance","email","petAffinity","profileLink"} & public.keys())
        self.call("GET","/me/wallet",x,expected=404)
        self.call("POST","/me/wallet",x,{"balance":900},404)

    def test_04_pagination_and_session_boundaries(self):
        a = self.account("短笺")
        x,email = a["token"],a["user"]["email"]
        posts = []
        for i in range(4):
            posts.append(self.publish(x,str(i),kind="long" if i==3 else "standard", **({"imageBase64":PIXEL,"articleTitle":"标题","articleLead":"前文"} if i==3 else {}))["id"])
        page1 = self.call("GET","/posts?mine=1&limit=2",x)
        self.assertEqual(self.call("GET","/revision",x)["revision"],page1["revision"])
        self.assertEqual([p["id"] for p in page1["items"]],posts[2:][::-1])
        page2 = self.call("GET","/posts?mine=1&limit=2&cursor="+page1["nextCursor"],x)
        self.assertEqual([p["id"] for p in page2["items"]],posts[:2][::-1])
        self.assertIsNone(page2["nextCursor"])
        login = {"email":email,"password":"local_pass1234"}
        tablet = self.call("POST","/auth/login",body={**login,"deviceClass":"tablet"})["token"]
        newer = self.call("POST","/auth/login",body=login)["token"]
        self.call("GET","/me",x,expected=401)
        self.call("GET","/me",tablet)
        self.call("POST","/auth/logout",newer,{})
        self.call("GET","/me",newer,expected=401)
        reset = {**login,"password":"12345!_reset","recoveryCode":a["recoveryCode"]}
        code = self.call("POST","/auth/reset",body=reset)["recoveryCode"]
        self.assertNotEqual(code,a["recoveryCode"])
        self.call("POST","/auth/reset",body=reset,expected=403)
        self.call("GET","/me",tablet,expected=401)
        valid = self.call("POST","/auth/login",body={"email":email,"password":reset["password"]})["token"]
        self.call("DELETE","/me",valid,{"password":login["password"]},403)
        self.call("DELETE","/me",valid,{"password":reset["password"]})
        self.call("GET","/me",valid,expected=401)

    def test_05_moderation_filter_governance_support(self):
        a,b = self.account("向晚"),self.account("小明")
        x,y = a["token"],b["token"]
        self.call("POST","/posts",x,{"text":"刷单返利","visibility":"public","requestId":"f"},422)
        p = self.publish(x)["id"]
        c = self.comment(y,p)
        report = self.call("POST","/reports",x,{"postId":p,"commentId":c["id"],"reason":"骚扰"})
        db = connect(self.database)
        try:
            db.execute("BEGIN IMMEDIATE")
            resolve_report(db,int(report["id"]),"remove","已核对评论内容。")
            db.commit()
        finally:
            db.close()
        self.call("GET",f"/posts/{p}/comments/{c['id']}",x,expected=404)
        info = self.call("GET","/notifications",x)["items"][0]
        self.assertEqual(info["kind"],"report")
        self.assertEqual(info["actorName"],"cats&dogs 社区")
        self.assertIsNone(info["postId"])
        self.assertIn("已核对",info["message"])
        case = self.call("POST","/me/support",x,{"text":"查询账号资料"})
        self.assertEqual(self.call("GET","/me/support",x)["items"][0]["id"],case["id"])
        self.assertEqual(self.call("GET","/me/support",y)["items"],[])
        self.call("GET","/me/rights",x,expected=404)
        self.call("DELETE",f"/posts/{p}",y,expected=404)

    def test_owner_erasure_revokes_long_posts_sticker_threads_media_and_usage(self):
        owner, reader = self.account("晴空"), self.account("白云")
        x, y = owner["token"], reader["token"]
        user_id = owner["user"]["id"]
        moods = "开心 大笑 比心 害羞 得意 委屈 生气 震惊 疑问 困了 加油 再见".split()
        codes = [f"[{pet}{mood}]" for pet in ("猫猫", "狗狗") for mood in moods]
        text = "🐾 早上好" + "".join(codes) + "[原样保留]"
        post = self.publish(x, text, imageBase64=PIXEL, kind="long", articleTitle="猫狗",articleLead="早上好",
                            deviceModel="测试手机", locationCity="法兰克福")
        self.review_fixture("post", post["id"])
        route = "/posts/" + post["id"]
        self.assertEqual(self.call("GET",route,y)["text"],text)
        comment = self.comment(y,post["id"],"".join(reversed(codes)))
        self.assertEqual(self.call("GET",route+"/comments",x)["items"][0]["text"],comment["text"])
        repost = self.call("POST",route+"/repost",y,{"requestId":"share-stickers"})
        self.assertEqual(self.call("POST","/posts/quote",x,{"kind":"long"})["remaining"],0)
        self.call("DELETE","/me",x,{"password":"local_pass1234"})
        self.call("GET","/me",x,expected=401)
        for path in (route,route+"/comments","/posts/"+repost["id"],post["imagePath"][3:]):
            self.call("GET",path,y,expected=404)
        self.assertEqual(self.call("POST","/posts/quote",y,{"kind":"standard"})["remaining"],2)
        with connect(self.database) as db:
            for table in ("post_publications","profile_links","agreement_receipts"):
                self.assertFalse(db.execute(f"SELECT 1 FROM {table} WHERE owner=?",(user_id,)).fetchone(),table)
            self.assertFalse(db.execute("SELECT 1 FROM images WHERE post=?",(post["id"],)).fetchone())
            self.assertFalse(db.execute("PRAGMA foreign_key_check").fetchall())

    def test_child_safety_reports_and_tickets_are_triaged_without_exposing_contents(self):
        a,b = self.account("春雨"), self.account("河流")
        x,y = a["token"],b["token"]
        post = self.publish(x)["id"]
        routine = self.call("POST","/me/support",y,{"text":"普通咨询"})["id"]
        report = {"postId":post,"reason":"不适宜内容"}
        initial = self.call("POST","/reports",y,report)
        # Native clients can submit first and add details later. A first escalation
        # must keep the original receipt and cannot be undone by a generic retry.
        for reason in ("不适宜内容 · 儿童安全，测试编号 123", "不适宜内容"):
            self.assertEqual(self.call("POST","/reports",y,{**report,"reason":reason}),initial)
        profile = self.call("POST","/reports",y,{**report,"userId":a["user"]["id"]})
        self.assertEqual(self.call("POST","/reports",y,{**report,"userId":a["user"]["id"],
                                                       "reason":"其他 · 儿 童 安 全"}),profile)
        urgent = self.call("POST","/me/support",y,{"text":"Ｃｈｉｌｄ safety concern"})["id"]
        cli = [sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database),
               "queue","--check-urgent"]
        result = subprocess.run(cli,capture_output=True,text=True)
        self.assertEqual(result.returncode,2,result.stderr)
        self.assertNotIn("测试编号",result.stdout)
        self.assertNotIn("concern",result.stdout)
        rows = json.loads(result.stdout)
        self.assertEqual([r["urgent"] for r in rows],sorted((r["urgent"] for r in rows),reverse=True))
        flags = {(r["kind"],str(r["id"])):r["urgent"] for r in rows}
        for ticket in (initial,profile):
            self.assertTrue(flags["report",ticket["id"]])
        self.assertTrue(flags["support",urgent])
        self.assertFalse(flags["support",routine])
        self.assertEqual(self.call("GET","/posts/"+post,y)["id"],post)

    def test_public_child_safety_form_and_operator_handoff(self):
        def page(path,form=None,expected=200):
            req = Request(self.base.removesuffix("/v1")+path,
                          data=urlencode(form).encode() if form is not None else None)
            try:
                response = urlopen(req,timeout=5)
            except HTTPError as error:
                response = error
            with response:
                self.assertEqual(response.status,expected)
                return response.read().decode()
        for source in ("/support","/privacy"):
            self.assertIn('href="/child-safety"',page(source))
        policy = page("/child-safety")
        self.assertIn("<title>儿童安全标准与举报 · cats&amp;dogs</title>",policy)
        for text in ("cats&amp;dogs","CSAE","CSAM","NCMEC","无需登录","90 天","请勿下载"):
            self.assertIn(text,policy)
        page("/child-safety",{"message":"    "},400)
        regular = page("/support/submit",{"message":"普通咨询"},201)
        received = page("/child-safety",{"message":"仅表单测试 123"},201)
        self.assertIn("已收到儿童安全举报",received)
        receipts = [page.split("<code>")[1].split("</code>")[0] for page in (regular,received)]
        self.assertIn("【儿童安全】",page("/support/status",{"receipt":receipts[1]}))
        cli = [sys.executable,str(Path(__file__).with_name("public_support.py")),"--db",str(self.database)]
        listing = subprocess.run(cli+["list","--check-urgent"],capture_output=True,text=True)
        self.assertEqual(listing.returncode,2,listing.stderr)
        self.assertEqual([line.split()[-1] for line in listing.stdout.splitlines()],["urgent","normal"])
        for secret in (*receipts,"仅表单测试","普通咨询"):
            self.assertNotIn(secret,listing.stdout)
        subprocess.run(cli+["reply",listing.stdout.split()[0],"已接手复核"],check=True)
        self.assertIn("已接手复核",page("/support/status",{"receipt":receipts[1]}))
        self.assertEqual(subprocess.run(cli+["list","--check-urgent"],capture_output=True).returncode,0)
        for receipt in receipts:
            page("/support/delete",{"receipt":receipt})

    def test_06_retired_routes_closed_and_data_not_published(self):
        a = self.account("陌生用户")
        x = a["token"]
        before = self.call("GET","/revision",x)["revision"]
        for path in ("/chats","/calls","/contacts","/invites","/messages","/gifts","/voip/token"):
            self.call("POST",path,x,{"text":"旧草稿"},404)
            self.call("GET",path,x,expected=404)
        self.call("POST","/posts",x,{"text":"旧草稿","visibility":"public","to":"2","requestId":"legacy"},400)
        self.call("GET","/posts",expected=401)
        self.assertEqual(self.call("GET","/revision",x)["revision"],before)
        self.assertEqual(self.call("GET","/posts?mine=1",x)["items"],[])

    def test_07_comments_seek_and_remove_parent(self):
        a,b = self.account("绘"),self.account("墨")
        x,y = a["token"],b["token"]
        post = self.publish(x)["id"]
        c1 = self.comment(y,post)
        c2 = self.comment(x,post,parent=c1["id"])
        c3 = self.comment(y,post)
        path = f"/posts/{post}/comments"
        first = self.call("GET",path+"?limit=1",y)
        self.assertEqual(first["items"][0]["id"],c1["id"])
        second = self.call("GET",path+"?limit=2&cursor="+first["nextCursor"],y)
        self.assertEqual([c["id"] for c in second["items"]],[c2["id"],c3["id"]])
        self.call("DELETE",path+"/"+c1["id"],y)
        self.call("GET",path+"/"+c2["id"],x,expected=404)
        self.assertEqual([c["id"] for c in self.call("GET",path,y)["items"]],[c3["id"]])


    def test_08_search_preserves_original_visibility(self):
        a,b = self.account("观潮"),self.account("微光")
        x,y = a["token"],b["token"]
        phrase = "灯火_100%测试"
        p = self.publish(x,phrase)
        rp = self.call("POST",f"/posts/{p['id']}/repost",y,{"requestId":"search-repost"})
        def search(token,term):
            return [r["id"] for r in self.call("GET","/posts?q="+quote(term),token)["items"]]
        self.assertEqual(search(y,phrase),[rp["id"],p["id"]])
        self.assertIn(p["id"],search(y,"观潮"))
        self.call("PATCH",f"/posts/{p['id']}",x,{"visibility":"private"})
        self.assertEqual(search(y,phrase),[])


    def test_09_push_job_checks_session_and_original_access(self):
        a,b = self.account("夏至"),self.account("澄")
        x,y = a["token"],b["token"]
        owner, email = a["user"]["id"],a["user"]["email"]
        registration = {"platform":"apns","token":"ab"*32}
        self.call("PUT","/me/push",x,registration)
        post = self.publish(x)["id"]
        self.comment(y,post)
        item = self.call("GET","/notifications",x)["items"][0]
        nid = item["id"]
        self.assertEqual(self.call("GET","/notifications/"+nid,x),item)
        self.call("GET","/notifications/"+nid,y,expected=404)
        db, payloads = connect(self.database),[]
        try:
            self.assertTrue(deliver_one(db,lambda job:payloads.append(job) or "retry"))
            self.assertFalse(deliver_one(db,lambda job:"sent"))
            self.assertEqual(payloads,[{**registration,"notificationId":nid}])
            db.execute("UPDATE push_outbox SET next_attempt=0")
            self.assertTrue(deliver_one(db,lambda job:"sent"))
            self.assertFalse(deliver_one(db,lambda job:"sent"))
            self.comment(y,post)
            hidden_notice = self.call("GET","/notifications",x)["items"][0]["id"]
            self.call("POST","/blocks",x,{"userId":b["user"]["id"]})
            self.assertFalse(deliver_one(db,lambda job:self.fail("blocked actor dispatched")))
            self.call("GET","/notifications/"+hidden_notice,x,expected=404)
            self.call("DELETE","/blocks/"+b["user"]["id"],x)
            self.comment(y,post)
            # A second phone login revokes old registration and queued delivery.
            x = self.call("POST","/auth/login",body={"email":email,"password":"local_pass1234"})["token"]
            self.assertEqual(db.execute("SELECT count(*) FROM push_outbox").fetchone()[0],0)
            self.call("PUT","/me/push",x,registration)
            self.comment(y,post)
            self.assertTrue(deliver_one(db,lambda job:"invalid"))
            self.assertEqual(db.execute("SELECT count(*) FROM push_registrations").fetchone()[0],0)
            self.call("PUT","/me/push",x,registration)
            self.comment(y,post)
            self.call("POST","/auth/logout",x,{})
            self.assertFalse(deliver_one(db,lambda job:self.fail("revoked session dispatched")))
        finally:
            db.close()


    def test_10_repost_card_uses_current_original_and_revocable_cover(self):
        a,b,c = (self.account(n) for n in ("原作者","转发者","读者"))
        x,y,z = [p["token"] for p in (a,b,c)]
        post=self.publish(x,"封面和文字",imageBase64=PIXEL)
        self.review_fixture("post",post["id"])
        share=self.call("POST","/posts/"+post["id"]+"/repost",y,{"text":"我的想法","requestId":"card"})
        self.assertEqual((share["originalId"],share["originalAuthorName"],share["originalAuthorId"]),
                         (post["id"],"原作者",a["user"]["id"]))
        self.assertEqual((share["originalCreatedAt"],share["authorName"],share["commentary"],share["text"]),
                         (post["createdAt"],"转发者","我的想法","封面和文字"))
        path="/posts/"+share["id"]
        again=self.call("POST",path+"/repost",z,{"requestId":"card-repeat"})
        self.assertEqual((again["originalId"],again["originalAuthorName"]),(post["id"],"原作者"))
        self.call("PATCH","/me",x,{"name":"新昵称","bio":""})
        current=self.call("GET",path,z)
        self.assertEqual(current["originalAuthorName"],"新昵称")
        cover=current["attachments"][0]
        source=(cover["thumbnailPath"] or cover["path"]).removeprefix("/v1")
        self.assertTrue(self.call("GET",source,z))
        self.call("POST","/blocks",x,{"userId":c["user"]["id"]})
        self.call("GET",path,z,expected=404)
        self.call("GET",source,z,expected=404)

    def test_11_migrate_legacy_accounts_preserves_stored_values_and_wallet(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"legacy.sqlite3"
            raw = sqlite3.connect(path)
            raw.executescript("""
                CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT,email TEXT NOT NULL UNIQUE COLLATE NOCASE,
                  name TEXT NOT NULL,bio TEXT NOT NULL DEFAULT '',password TEXT NOT NULL,recovery TEXT NOT NULL,
                  hair INTEGER NOT NULL DEFAULT 1,top INTEGER NOT NULL DEFAULT 1,bottom INTEGER NOT NULL DEFAULT 1,
                  shoes INTEGER NOT NULL DEFAULT 1,accessory INTEGER NOT NULL DEFAULT 1,version INTEGER NOT NULL DEFAULT 1,
                  visible INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE wallet_entries(owner INTEGER, amount INTEGER);
                INSERT INTO wallet_entries VALUES(1,65);
                CREATE TABLE entitlements(owner INTEGER,slot TEXT,variant INTEGER,source TEXT,acquired INTEGER);
                INSERT INTO entitlements VALUES(2,'top',2,'saved',1234);
                INSERT INTO users(email,name,password,recovery) VALUES('old-a@example.test','A','unused','unused');
                INSERT INTO users(email,name,password,recovery,top,version,visible) VALUES('old-b@example.test','B','unused','unused',2,3,0);
            """)
            raw.close()
            initialize(path)
            initialize(path)
            db = connect(path)
            try:
                first = db.execute("SELECT * FROM users WHERE id=1").fetchone()
                self.assertEqual([first[s] for s in ('hair','top','bottom','shoes','accessory','visible')],[1,1,1,1,1,0])
                self.assertEqual(db.execute("SELECT count(*) FROM entitlements WHERE owner=1").fetchone()[0],0)
                old = db.execute("SELECT * FROM users WHERE id=2").fetchone()
                self.assertEqual((old["top"],old["visible"]),(2,0))
                self.assertEqual(db.execute("SELECT count(*) FROM entitlements WHERE owner=2").fetchone()[0],1)
                self.assertEqual(db.execute("SELECT sum(amount) FROM wallet_entries").fetchone()[0],65)
                self.assertEqual(tuple(db.execute("SELECT * FROM entitlements").fetchone()),(2,"top",2,"saved",1234))
            finally:
                db.close()


    def test_12_report_scoped_original_repost_and_unrelated_image(self):
        a,b = self.account("投诉人"),self.account("图片作者")
        x,y = a["token"],b["token"]
        pi = self.publish(y,imageBase64=PIXEL)["id"]
        self.review_fixture("post",pi)
        repost = self.call("POST",f"/posts/{pi}/repost",x,{"requestId":"mod-media"})["id"]
        empty = self.publish(y,text="纯文字")["id"]
        tool = Path(__file__).with_name("moderate.py")
        with tempfile.TemporaryDirectory() as folder:
            for pid in (pi,repost,empty):
                rid = self.call("POST","/reports",x,{"postId":pid,"reason":"媒体复核"})["id"]
                dest = Path(folder)/f"{rid}.png"
                command = [sys.executable,str(tool),"--db",str(self.database),"report",rid,"--image",str(dest)]
                exported = subprocess.run(command,capture_output=True)
                if pid == empty:
                    self.assertNotEqual(exported.returncode,0)
                    self.assertFalse(dest.exists())
                else:
                    self.assertEqual(exported.returncode,0,exported.stderr)
                    self.assertEqual(dest.read_bytes(),base64.b64decode(PIXEL))
                    self.assertEqual(stat.S_IMODE(dest.stat().st_mode),0o600)
                    self.assertNotEqual(subprocess.run(command,capture_output=True).returncode,0)

    def test_13_billing_routes_are_unavailable_to_authenticated_clients(self):
        token = self.account("测试账号")["token"]
        for route in ("/me/wallet","/me/shop/credit","/me/rights","/me/apple-transactions",
                      "/me/apple-store","/apple/notifications/sandbox","/apple/notifications/production"):
            self.call("GET",route,token,expected=404)
            self.call("POST",route,token,{},404)

    @unittest.skipUnless(Image is not None or shutil.which("sips"),"thumbnail encoder unavailable")
    def test_14_thumbnail_and_original_share_access_checks(self):
        a,b = self.account("摄影人"),self.account("看图人")
        x,y = a["token"],b["token"]
        rng = random.Random(47)
        def chunk(tag,data):
            return struct.pack(">I",len(data))+tag+data+struct.pack(">I",zlib.crc32(tag+data))
        raw = b"".join(b"\0"+rng.randbytes(512*3) for _ in range(256))
        png = (b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",512,256,8,2,0,0,0))+
               chunk(b"IDAT",zlib.compress(raw))+chunk(b"IEND",b""))
        post = self.publish(x,imageBase64=base64.b64encode(png).decode())
        self.review_fixture("post",post["id"])
        thumb = post["thumbnailPath"][3:]
        full = post["imagePath"][3:]
        small = self.call("GET",thumb,y)
        self.assertTrue(small.startswith(b"\xff\xd8"))
        self.assertLess(len(small),len(png))
        self.assertEqual(self.call("GET",full,y),png)
        self.call("PATCH","/posts/"+post["id"],x,{"visibility":"private"})
        self.call("GET",thumb,y,expected=404)
        self.call("GET",full,y,expected=404)


    def test_15_profile_publications_score_visibility_paging_and_read_only(self):
        a,b,c,d = [self.account(n) for n in ("作者","来访者","投票人","原作者")]
        x,y,z,w = [u["token"] for u in (a,b,c,d)]
        aid,bid,cid = [u["user"]["id"] for u in (a,b,c)]
        self.assertEqual(a["user"]["publication"],{"postCount":0,"originalCount":0,"repostCount":0,"lastPublishedAt":None})
        self.assertIsNone(a["user"]["score"]["value"])
        original = self.publish(x)["id"]
        other = self.publish(w)["id"]
        repost = self.call("POST",f"/posts/{other}/repost",x,{"requestId":"public-profile-repost"})["id"]
        hidden = self.publish(x,visibility="private")["id"]
        profile = f"/users/{aid}?postId={original}"
        posts = f"/users/{aid}/posts?postId={original}"
        for token,pid,vote in [(x,original,1),(y,original,1),(z,original,-1),(y,repost,1),(x,hidden,1)]:
            self.call("PUT",f"/posts/{pid}/reaction",token,{"value":vote})
        data = self.call("GET",profile,y)
        pub = data["publication"]
        self.assertEqual((pub["postCount"],pub["originalCount"],pub["repostCount"]),(2,1,1))
        self.assertEqual((data["score"]["sampleCount"],data["score"]["value"],data["score"]["maximum"]),(3,6,100))
        self.assertIsInstance(pub["lastPublishedAt"],int)
        first = self.call("GET",posts+"&limit=1",y)
        self.assertEqual(first["revision"],data["revision"])
        self.assertEqual(first["items"][0]["id"],repost)
        self.assertEqual(first["items"][0]["originalId"],other)
        second = self.call("GET",posts+"&limit=1&cursor="+first["nextCursor"],y)
        self.assertEqual(second["items"][0]["id"],original)
        self.assertIsNone(second["nextCursor"])
        self.assertEqual([r["id"] for r in self.call("GET","/me/posts",x)["items"]],[repost,original])
        self.assertIn(hidden,[r["id"] for r in self.call("GET","/posts?mine=1",x)["items"]])
        self.call("PATCH",f"/users/{aid}",y,{"score":5,"name":"更改"},404)
        self.call("PUT",f"/users/{aid}/posts",y,{"text":"伪造"},404)
        self.call("GET",f"/users/{aid}/posts?postId={other}",y,expected=404)
        self.call("POST","/blocks",y,{"userId":cid})
        self.assertEqual(self.call("GET",profile,y)["score"]["value"],4)
        self.call("DELETE","/blocks/"+cid,y)
        self.call("POST","/blocks",x,{"userId":cid})
        self.assertEqual(self.call("GET",profile,y)["score"]["sampleCount"],2)
        self.call("PUT",f"/posts/{original}/reaction",y,{"value":0})
        self.assertEqual(self.call("GET",profile,y)["score"]["value"],2)
        self.call("PATCH",f"/posts/{other}",w,{"visibility":"private"})
        # Even the owner of the hidden source sees a public postcard with no private repost.
        self.assertEqual(self.call("GET",profile,w)["publication"]["repostCount"],0)
        self.assertEqual([r["id"] for r in self.call("GET",posts,w)["items"]],[original])
        self.call("POST","/blocks",x,{"userId":bid})
        self.call("GET",profile,y,expected=404)
        self.call("GET",posts,y,expected=404)
        self.call("DELETE",f"/posts/{original}",x)
        self.call("GET",profile,w,expected=404)
        self.assertEqual(self.call("GET","/me",x)["publication"]["postCount"],0)

    def test_16_commenter_profile_may_have_no_public_posts(self):
        a,b = self.account("访问者"),self.account("阅读者")
        x,y = a["token"],b["token"]
        pid = self.publish(x)["id"]
        self.publish(y,visibility="private")
        c = self.comment(y,pid)
        path = "/users/"+b["user"]["id"]
        person = self.call("GET",path+"?postId="+pid,x)
        self.assertEqual(person["publication"]["postCount"],0)
        self.assertEqual((person["score"]["sampleCount"],person["score"]["value"]),(1,2))
        self.assertEqual(self.call("GET",path+"/posts?postId="+pid,x)["items"],[])
        self.call("DELETE",f"/posts/{pid}/comments/{c['id']}",y)
        self.call("GET",path+"?postId="+pid,x,expected=404)


    def test_17_read_only_user_share_profile_and_engagement(self):
        a,b,c = [self.account(n) for n in ("纯读者","纯读者的作者","参观者")]
        x,y,z = [u["token"] for u in (a,b,c)]
        ai,bi = a["user"]["id"],b["user"]["id"]
        post = self.publish(y)["id"]
        path = "/posts/"+post
        self.assertIsNone(a["user"]["profileLink"])
        link = self.call("POST","/me/profile-link",x,{})["token"]
        self.assertEqual(self.call("POST","/me/profile-link",x,{})["token"],link)
        self.assertEqual(self.call("GET","/me",x)["profileLink"],link)
        profile = "/profiles/"+link
        self.assertNotIn("wardrobe",self.call("GET",profile,x))
        rev = self.call("GET","/revision",x)["revision"]
        self.call("PUT",path+"/view",x,{"viewer":bi},400)
        self.call("PUT",path+"/view",x,{})
        self.call("PUT",path+"/view",x,{})
        self.call("PUT",path+"/view",y,{})
        self.assertEqual(self.call("GET","/revision",x)["revision"],rev)
        self.assertEqual(self.call("GET",path,y)["viewCount"],1)
        self.assertEqual(self.call("GET","/notifications",y)["items"],[])
        read_only = self.call("GET",profile,z)
        self.assertEqual(set(read_only),{"id","name","bio","city","website","isFollowing","followsMe","followingCount","followerCount","publication","score","revision"})
        self.assertEqual((read_only["score"]["value"],read_only["score"]["sampleCount"]),(1,1))
        self.assertEqual(self.call("GET",profile+"/posts",z)["items"],[])
        self.call("PUT",path+"/reaction",x,{"value":1})
        comments = [self.comment(x,post) for _ in range(2)]
        def totals(token):
            s = self.call("GET","/me",token)["score"]
            return s["value"],s["sampleCount"]
        self.assertEqual(totals(x),(4,3))
        self.assertEqual(totals(y),(5,3))
        self.call("PUT",path+"/reaction",x,{"value":-1})
        self.assertEqual(totals(x),(4,3))
        self.assertEqual(totals(y),(5,3))
        self.call("PUT",path+"/reaction",x,{"value":0})
        for cmt in comments:
            self.call("DELETE",path+"/comments/"+cmt["id"],x)
        self.assertEqual(totals(y),(1,1))
        self.call("PATCH",path,y,{"visibility":"private"})
        self.assertEqual(totals(x),(None,0))
        self.assertEqual(totals(y),(None,0))
        self.call("PUT",path+"/view",x,{},404)
        self.assertIsNone(self.call("GET",path,y)["viewCount"])
        self.call("PATCH",path,y,{"visibility":"public"})
        self.call("POST","/blocks",z,{"userId":bi})
        self.assertIsNone(self.call("GET",profile,z)["score"]["value"])
        self.call("DELETE","/blocks/"+bi,z)
        self.call("POST","/blocks",y,{"userId":ai})
        self.assertIsNone(self.call("GET",profile,z)["score"]["value"])
        self.assertEqual(self.call("GET",path,y)["viewCount"],0)
        self.call("GET",profile,y,expected=404)
        self.call("GET",profile+"/posts",y,expected=404)
        self.call("DELETE","/me/profile-link",x)
        self.call("GET",profile,z,expected=404)
        self.call("GET",profile+"/posts",x,expected=404)
        self.assertNotEqual(link,self.call("POST","/me/profile-link",x,{})["token"])
        for ep in ("/me/views","/views",path+"/viewers",profile+"/history"):
            self.call("GET",ep,z,expected=404)

    def test_18_score_utc_window_daily_cap_total_cap_and_dog_like(self):
        a,b = self.account("窗口读者"),self.account("窗口作者")
        x,y = a["token"],b["token"]
        aid = int(a["user"]["id"])
        posts = []
        for n in range(12):
            with patch("editor.now", return_value=now() - (n//3)*86400):
                posts.append(int(self.publish(y)["id"]))
        db = connect(self.database)
        day = now()//86400
        try:
            db.executemany("INSERT INTO post_views VALUES(?,?,?)",[(p,aid,day) for p in posts])
            score = self.call("GET","/me",x)["score"]
            self.assertEqual((score["value"],score["sampleCount"],score["maximum"]),(10,12,100))
            db.executemany("INSERT INTO post_views VALUES(?,?,?)",[(p,aid,day-i) for p in posts for i in range(1,12)])
            db.execute("INSERT INTO post_views VALUES(?,?,?)",(posts[0],aid,day-30))
            self.assertEqual(self.call("GET","/me",x)["score"]["value"],100)
            self.assertEqual(self.call("GET","/me",x)["score"]["sampleCount"],144)
            self.assertEqual(self.call("GET","/posts/"+str(posts[0]),y)["viewCount"],12)
            db.execute("DELETE FROM post_views WHERE viewer=? AND day>=?",(aid,day-29))
            self.assertIsNone(self.call("GET","/me",x)["score"]["value"])
            self.server.retention_day = day-1
            self.server.service_actions()
            self.assertFalse(db.execute("SELECT 1 FROM post_views WHERE viewer=? AND day=?",(aid,day-30)).fetchone())
            self.call("PUT","/posts/"+str(posts[0])+"/reaction",x,{"value":-1})
            score = self.call("GET","/me",y)["score"]
            self.assertEqual((score["value"],score["sampleCount"]),(2,1))
            db.execute("UPDATE post_votes SET changed_at=? WHERE target=?",(86400*(day-29)-1,posts[0]))
            self.assertIsNone(self.call("GET","/me",y)["score"]["value"])
            cmt = self.comment(x,str(posts[0]))
            db.execute("UPDATE comments SET created=? WHERE id=?",(86400*(day-29),cmt["id"]))
            self.assertEqual(self.call("GET","/me",y)["score"]["value"],2)
            db.execute("UPDATE comments SET created=created-1 WHERE id=?",(cmt["id"],))
            self.assertIsNone(self.call("GET","/me",y)["score"]["value"])
        finally:
            db.close()


    def test_19_trends_unicode_rank_scope_and_real_pagination(self):
        a,b,c = (self.account(n) for n in ("话题作者","话题读者","另一作者"))
        x,y,z = a["token"],b["token"],c["token"]
        tag = "城市散步" + uuid4().hex[:4]
        p1 = self.publish(x,"今天#"+tag+"#很好看")["id"]
        p2 = self.publish(z,"早安 ＃"+tag+"＃#春天#街上见")["id"]
        p3 = self.publish(z,"下午的日记 #Spring #Café #Café")["id"]
        self.publish(x,"#"+tag+"# 未公开草稿",visibility="private")
        fallback = "雨停后的门廊"+uuid4().hex[:4]
        pf = self.publish(x,fallback+"。把画收进帆布袋。")["id"]
        from unittest.mock import patch
        tick = now()
        def hot():
            nonlocal tick
            tick += 600
            with patch("trends.now",return_value=tick):
                return {r["topic"]:r for r in self.call("GET","/trends",y)["items"]}
        before = hot()[tag]
        self.assertEqual(before["postCount"],2)
        self.call("PUT",f"/posts/{p1}/reaction",y,{"value":1})
        self.assertEqual(hot()[tag]["score"],before["score"]+6)
        self.call("PUT",f"/posts/{p1}/reaction",y,{"value":-1})
        self.assertEqual(hot()[tag]["score"],before["score"]+6)
        self.comment(y,p1)
        self.assertEqual(hot()[tag]["score"],before["score"]+6)
        self.assertIn("春天",hot())
        self.assertEqual(hot()["Café"]["postCount"],1)
        self.assertIn(fallback,hot())
        topic = "/posts?topic="+quote(tag)
        page1 = self.call("GET",topic+"&limit=1",y)
        self.assertEqual([p["id"] for p in page1["items"]],[p2])
        page2 = self.call("GET",topic+"&limit=1&cursor="+page1["nextCursor"],y)
        self.assertEqual([p["id"] for p in page2["items"]],[p1])
        self.assertEqual([p["id"] for p in self.call("GET","/posts?topic=SPRING",y)["items"]],[p3])
        self.assertEqual([p["id"] for p in self.call("GET","/posts?topic="+quote(fallback),y)["items"]],[pf])
        self.call("POST","/blocks",y,{"userId":a["user"]["id"]})
        self.assertEqual(hot()[tag]["postCount"],1)
        self.assertNotIn(fallback,hot())
        self.call("DELETE",f"/posts/{p2}",z)
        self.assertNotIn(tag,hot())
        self.assertEqual(self.call("GET",topic,y)["items"],[])

    def test_20_video_and_voice_ranges_validation_retries_and_revocation(self):
        a,b = self.account("视频拍摄者"),self.account("听众")
        x,y = a["token"],b["token"]
        assets = Path(__file__).with_name("test_media")
        video = (assets/"coast.mp4").read_bytes()
        audio = (assets/"tone.m4a").read_bytes()
        encode = lambda data:base64.b64encode(data).decode()
        post_body = {"text":"","visibility":"public","requestId":"media-video","videoBase64":encode(video)}
        post = self.call("POST","/posts",x,post_body)
        pid = post["id"]
        self.review_fixture("post",pid)
        self.assertAlmostEqual(post["videoDuration"],2,places=1)
        self.assertIsNone(post["imagePath"])
        self.assertTrue(self.call("GET",post["thumbnailPath"][3:],y).startswith(b"\xff\xd8"))
        self.assertEqual(self.call("POST","/posts",x,post_body)["id"],pid)
        self.call("POST","/posts",x,{**post_body,"requestId":"mixed","imageBase64":PIXEL},400)
        self.call("POST","/posts",x,{**post_body,"requestId":"bad-video","videoBase64":encode(b'fake video')},400)
        self.call("POST","/posts",x,{**post_body,"requestId":"audio-in-video","videoBase64":encode(audio)},400)
        self.call("POST","/posts",x,{**post_body,"requestId":"client-claims","aiLabel":"ai_generated"},400)
        cm = {"text":"","audioBase64":encode(audio),"requestId":"voice-retry"}
        comment = self.call("POST",f"/posts/{pid}/comments",y,cm)
        self.review_fixture("comment",comment["id"])
        self.assertGreater(comment["audioDuration"],0)
        self.assertEqual(self.call("POST",f"/posts/{pid}/comments",y,cm)["id"],comment["id"])
        self.call("POST",f"/posts/{pid}/comments",y,{**cm,"requestId":"wrong-audio","audioBase64":encode(video)},400)
        self.call("POST",f"/posts/{pid}/comments",y,{"text":"","requestId":"blank-no-voice"},400)
        def segment(path, token, method, range_value, expected):
            headers={"Authorization":"Bearer "+token}
            if range_value: headers["Range"]=range_value
            req=Request(self.base+path[3:],method=method,headers=headers)
            try: res=urlopen(req,timeout=10)
            except HTTPError as error: res=error
            with res:
                blob = res.read()
                self.assertEqual(res.status,expected,blob[:150])
                return res.headers,blob
        from media_privacy import distributable
        safe_video=distributable(video,"video/mp4")
        safe_audio=distributable(audio,"audio/mp4")
        for path,blob,mime in [(post["videoPath"],safe_video,"video/mp4"),(comment["audioPath"],safe_audio,"audio/mp4")]:
            headers,chunk=segment(path,x,"GET","bytes=4-14",206)
            self.assertEqual(chunk,blob[4:15])
            self.assertEqual(headers["Content-Range"],f"bytes 4-14/{len(blob)}")
            self.assertEqual(headers.get_content_type(),mime)
            head,empty=segment(path,x,"HEAD",None,200)
            self.assertEqual((head["Content-Length"],empty),(str(len(blob)),b""))
            self.assertEqual(segment(path,x,"GET","bytes=-5",206)[1],blob[-5:])
            self.assertEqual(segment(path,x,"GET","bytes=999999999-",416)[0]["Content-Range"],f"bytes */{len(blob)}")
            segment(path,"","GET","bytes=4-14",401)
        original_repost=self.call("POST",f"/posts/{pid}/repost",y,{"requestId":"v-repost"})
        self.assertEqual(self.call("GET",original_repost["videoPath"][3:],x),safe_video)
        self.call("PATCH",f"/posts/{pid}",x,{"visibility":"private"})
        for path in (post["videoPath"],comment["audioPath"],original_repost["videoPath"],post["thumbnailPath"]):
            self.call("GET",path[3:],y,expected=404)
        self.call("DELETE",f"/posts/{pid}",x)
        db=connect(self.database)
        try:
            self.assertIsNone(db.execute("SELECT post FROM video_posts WHERE post=?",(pid,)).fetchone())
            self.assertIsNone(db.execute("SELECT comment FROM voice_comments WHERE comment=?",(comment["id"],)).fetchone())
        finally: db.close()

    def test_21_single_upload_declared_source_rejected_before_storage(self):
        from test_media_privacy import marked_png
        a,b=self.account("原文件作者"),self.account("查看者")
        x,y=a["token"],b["token"]
        body={"text":"AI 辅助校对的文字","visibility":"public","requestId":uuid4().hex,
              "imageBase64":base64.b64encode(marked_png()).decode()}
        denied=self.call("POST","/posts",x,body,422)
        self.assertEqual(denied["error"],"ai_media_prohibited")
        self.assertIn("AI",denied["message"])
        self.assertEqual(self.call("GET","/posts?mine=1",x)["items"],[])
        # A denied request never becomes a receipt, and a different original may replace it.
        p=self.call("POST","/posts",x,{**body,"imageBase64":PIXEL})
        self.review_fixture("post",p["id"])
        repost=self.call("POST","/posts/"+p["id"]+"/repost",y,{"requestId":"ordinary-image"})
        for post in (p,repost):
            for item in (post,post["attachments"][0]):
                self.assertEqual((item["aiLabel"],item["aiSource"]),(None,None))

    def test_22_retired_language_routes_reject_before_reading_request_body(self):
        import http.client
        token=self.account("系统听写")["token"]
        for endpoint in ("/translations","/voice/transcribe"):
            self.call("POST",endpoint,"",{},401)
            # Send only headers: a retired endpoint must reply without waiting for the recording.
            client=http.client.HTTPConnection("127.0.0.1",self.server.server_port,timeout=3)
            try:
                client.putrequest("POST","/v1"+endpoint)
                client.putheader("Authorization","Bearer "+token)
                client.putheader("Content-Length","3200000")
                client.endheaders()
                with client.getresponse() as reply:
                    self.assertEqual(reply.status,410)
                    self.assertEqual(json.loads(reply.read())["error"],"device_processing_required")
            finally:
                client.close()

    def test_23_historical_predictions_stay_private_through_idempotent_upgrade(self):
        from storage import fetch_post,post_json
        with tempfile.TemporaryDirectory() as folder:
            db_file=Path(folder)/"legacy.sqlite3"
            initialize(db_file)
            db=connect(db_file)
            try:
                db.execute("INSERT INTO users(email,name,password,recovery) VALUES('legacy@example.test','图文作者','x','x')")
                for _ in range(3):
                    db.execute("INSERT INTO posts(author,body,visibility,created) VALUES(1,'旧文件','public',?)",(now(),))
                original=base64.b64decode(PIXEL)
                db.executemany("INSERT INTO images VALUES(?,'image/png',?)",[(n,original) for n in (1,2)])
                db.execute("DROP TABLE media_labels")
                db.execute("CREATE TABLE media_labels(post INTEGER PRIMARY KEY REFERENCES posts ON DELETE CASCADE,label TEXT)")
                db.executemany("INSERT INTO media_labels VALUES(?,?)",[(1,"ai_generated"),(2,"likely_ai")])
                db.execute("""INSERT INTO post_attachments(post,position,mime,data,label,inspection)
                              VALUES(3,0,'image/png',?,'likely_ai','vision_v1')""",(original,))
                db.execute("DELETE FROM migrations WHERE name='declared_sources_v1'")
                initialize(db_file)
                revision=db.execute("SELECT revision FROM state").fetchone()[0]
                initialize(db_file)
                self.assertEqual(db.execute("SELECT revision FROM state").fetchone()[0],revision)
                for n,source in ((1,"recorded"),(2,None),(3,None)):
                    post=post_json(fetch_post(db,1,n))
                    for item in (post,post["attachments"][0]):
                        self.assertEqual(item["aiSource"],source)
                        self.assertEqual(item["aiLabel"],"ai_generated" if source else None)
                self.assertEqual(db.execute("SELECT label FROM media_labels WHERE post=2").fetchone()[0],"likely_ai")
                self.assertEqual(tuple(db.execute("SELECT label,data FROM post_attachments WHERE post=3").fetchone()),("likely_ai",original))
            finally:
                db.close()

    def test_24_wav_comment_omitted_caption_and_duration_bounds(self):
        a,b=self.account("音频作者"),self.account("收听者")
        x,y=a["token"],b["token"]
        pid=self.publish(x)["id"]
        route=f"/posts/{pid}/comments"
        def wav(frames):
            memory=io.BytesIO()
            with wave.open(memory,"wb") as writer:
                writer.setparams((1,2,8000,0,"NONE",""))
                writer.writeframes(bytes(frames*2))
            return memory.getvalue()
        raw=wav(800)
        c=self.call("POST",route,y,{"requestId":"only-clip","audioBase64":base64.b64encode(raw).decode()})
        self.assertEqual(c["text"],"")
        self.review_fixture("comment",c["id"])
        self.assertAlmostEqual(c["audioDuration"],0.1)
        self.assertEqual(self.call("GET",c["audioPath"][3:],x),raw)
        for key,invalid in [("overlong",wav(60*8000+1)),("short-file",raw[:-400])]:
            self.call("POST",route,y,{"requestId":key,"audioBase64":base64.b64encode(invalid).decode()},400)
        report=self.call("POST","/reports",x,{"postId":pid,"commentId":c["id"],"reason":"检查音频"})
        with tempfile.TemporaryDirectory() as folder:
            output=Path(folder)/"reported.wav"
            check=subprocess.run([sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database),
                                  "report",report["id"],"--media",str(output)],capture_output=True)
            self.assertEqual(check.returncode,0,check.stderr)
            self.assertEqual(output.read_bytes(),raw)
            self.assertEqual(stat.S_IMODE(output.stat().st_mode),0o600)
        self.call("DELETE",route+"/"+c["id"],y)
        self.call("GET",c["audioPath"][3:],x,expected=404)

    def test_25_topic_index_migration_expiry_and_hidden_repost_original(self):
        a,b=self.account("旧主题作者"),self.account("转发用户")
        x,y=a["token"],b["token"]
        label="迁移"+uuid4().hex[:5]
        old=self.publish(x,"昨天#"+label+"#散步")["id"]
        query="/posts?topic="+quote(label)
        repost=self.call("POST",f"/posts/{old}/repost",y,{"requestId":"topics"})["id"]
        self.assertEqual([p["id"] for p in self.call("GET",query,y)["items"]],[repost,old])
        # Simulate a service snapshot that predates the topic schema migration.
        db=connect(self.database)
        try:
            db.execute("DELETE FROM post_topics WHERE post=?",(old,))
            db.execute("DELETE FROM migrations WHERE name='topics_v1'")
        finally: db.close()
        initialize(self.database)
        self.assertEqual([p["id"] for p in self.call("GET",query,y)["items"]],[repost,old])
        self.call("PATCH",f"/posts/{old}",x,{"visibility":"private"})
        self.assertEqual(self.call("GET",query,x)["items"],[])
        self.call("PATCH",f"/posts/{old}",x,{"visibility":"public"})
        db=connect(self.database)
        try: db.execute("UPDATE posts SET created=? WHERE id IN (?,?)",(now()-8*86400,old,repost))
        finally: db.close()
        self.assertFalse(self.call("GET",query,y)["items"])
        self.assertFalse(any(i["topic"]==label for i in self.call("GET","/trends",y)["items"]))


    def test_26_pending_quarantines_media_then_private_withdrawal_and_review(self):
        a,b=self.account("送审人"),self.account("访客")
        x,y=a["token"],b["token"]
        tag="候审"+uuid4().hex[:6]
        body={"text":"#"+tag+"#","imageBase64":PIXEL,"visibility":"public","requestId":"check-visibility"}
        p=self.call("POST","/posts",x,body)
        pid,aid=p["id"],a["user"]["id"]
        self.assertEqual(p["moderationStatus"],"pending")
        self.assertEqual(self.call("POST","/posts",x,body),p)
        self.call("POST","/posts",x,{**body,"moderationStatus":"published"},400)
        self.call("POST","/moderation/review",x,{"id":pid,"action":"approve"},404)
        self.assertEqual(self.call("GET","/posts/"+pid,x)["imagePath"],p["imagePath"])
        for path in ("/posts/"+pid,p["imagePath"][3:],f"/users/{aid}?postId={pid}"):
            self.call("GET",path,y,expected=404)
        self.assertEqual(self.call("GET","/posts?q="+quote(tag),y)["items"],[])
        self.assertNotIn(tag,[i["topic"] for i in self.call("GET","/trends",x)["items"]])
        self.assertEqual(self.call("GET","/me/posts",x)["items"],[])
        self.call("POST","/posts/"+pid+"/repost",x,{"requestId":"bypass"},409)
        self.call("PATCH","/posts/"+pid,x,{"visibility":"private"})
        with self.assertRaises(ValueError): self.review_fixture("post",pid)
        self.call("PATCH","/posts/"+pid,x,{"visibility":"public"})
        self.call("GET",p["imagePath"][3:],y,expected=404)
        with tempfile.TemporaryDirectory() as temp:
            output=Path(temp)/"candidate.png"
            cli=[sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database),"inspect","post",pid,"--media",str(output)]
            self.assertEqual(subprocess.run(cli,capture_output=True).returncode,0)
            self.assertEqual(stat.S_IMODE(output.stat().st_mode),0o600)
            self.assertEqual(output.read_bytes(),base64.b64decode(PIXEL))
            self.assertNotEqual(subprocess.run(cli,capture_output=True).returncode,0)
        self.review_fixture("post",pid)
        self.assertEqual(self.call("GET","/posts/"+pid,y)["moderationStatus"],"published")
        with self.assertRaises(ValueError): self.review_fixture("post",pid)
        self.assertIn(tag,[i["topic"] for i in self.call("GET","/trends",y)["items"]])
        copy=self.call("POST",f"/posts/{pid}/repost",y,{"requestId":"rated-copy"})
        rid=self.call("POST","/reports",x,{"postId":copy["id"],"reason":"复核转发内容"})["id"]
        self.assertEqual(self.call("POST","/reports",x,{"postId":copy["id"],"reason":"相同问题重试"})["id"],rid)
        with connect(self.database) as db:
            db.execute("BEGIN IMMEDIATE")
            resolve_report(db,int(rid),"remove","已核实原内容违规")
            self.assertEqual(str(db.execute("SELECT subject FROM report_subjects WHERE report=?",(rid,)).fetchone()[0]),aid)
            self.assertFalse(db.execute("SELECT 1 FROM images WHERE post=?",(pid,)).fetchone())
        for item in (p,copy):
            self.call("GET","/posts/"+item["id"],y,expected=404)
            self.call("GET",item["imagePath"][3:],x,expected=404)

    def test_27_unapproved_voice_hidden_and_rejection_cleans_binary(self):
        a,b=self.account("讨论作者"),self.account("语音回复")
        x,y=a["token"],b["token"]
        pid=self.publish(x)["id"]
        route=f"/posts/{pid}/comments"
        audio=base64.b64encode((Path(__file__).with_name("test_media")/"tone.m4a").read_bytes()).decode()
        body={"requestId":"recorded","audioBase64":audio,"text":"转写与声音都要审核"}
        cm=self.call("POST",route,y,body)
        self.assertEqual(cm["moderationStatus"],"pending")
        self.assertEqual(self.call("GET",route,x)["items"],[])
        self.assertEqual(self.call("GET","/posts/"+pid,x)["commentCount"],0)
        self.assertIsNone(self.call("GET","/me",x)["score"]["value"])
        self.assertEqual(self.call("GET","/notifications",x)["items"],[])
        self.assertEqual(self.call("GET","/notifications",y)["items"],[])
        self.call("GET",cm["audioPath"][3:],x,expected=404)
        self.call("POST","/translations",x,{"postId":pid,"commentId":cm["id"],"targetLanguage":"en"},410)
        self.review_fixture("comment",cm["id"])
        self.assertEqual(self.call("GET",route,x)["items"][0]["moderationStatus"],"published")
        self.assertEqual(self.call("GET","/notifications",x)["items"][0]["commentId"],cm["id"])
        self.assertEqual(self.call("GET","/me",x)["score"]["sampleCount"],1)
        denied=self.call("POST",route,y,{**body,"requestId":"rejected"})
        self.review_fixture("comment",denied["id"],"reject")
        self.call("GET",denied["audioPath"][3:],y,expected=404)
        with connect(self.database) as db:
            self.assertFalse(db.execute("SELECT 1 FROM voice_comments WHERE comment=?",(denied["id"],)).fetchone())
            self.assertEqual(db.execute("SELECT count(*) FROM notifications WHERE recipient=? AND comment=?",(a["user"]["id"],cm["id"])).fetchone()[0],1)
        self.assertIn("未通过",self.call("GET","/notifications",y)["items"][0]["message"])

    def test_28_platform_suspension_preserves_appeal_and_account_erasure(self):
        a,b=self.account("限制账号"),self.account("限制账号阅读者")
        x,y,aid=a["token"],b["token"],a["user"]["id"]
        p=self.publish(x)["id"]
        link=self.call("POST","/me/profile-link",x,{})["token"]
        with connect(self.database) as db:
            db.execute("BEGIN IMMEDIATE")
            suspend(db,int(aid),"已核实反复骚扰。")
        self.call("GET","/me",x,expected=401)
        self.call("GET","/posts/"+p,y,expected=404)
        self.call("GET","/profiles/"+link,y,expected=404)
        login=self.call("POST","/auth/login",body={"email":a["user"]["email"],"password":"local_pass1234"})
        token=login["token"]
        self.assertEqual(self.call("GET","/me",token)["id"],aid)
        for method,path,body in [("GET","/posts",None),("POST","/posts",{"text":"发表","visibility":"public","requestId":"blocked"}),
                                 ("PUT","/me/push",{"platform":"apns","token":"a"*64})]:
            self.assertEqual(self.call(method,path,token,body,403)["error"],"account_suspended")
        ticket=self.call("POST","/me/support",token,{"text":"请复核限制"})["id"]
        cli=[sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database),"reply",ticket,"已收到申诉，已复核记录。"]
        self.assertEqual(subprocess.run(cli,capture_output=True).returncode,0)
        self.assertEqual(self.call("GET","/me/support",token)["items"][0]["reply"],"已收到申诉，已复核记录。")
        self.call("DELETE","/me",token,{"password":"local_pass1234"})
        self.call("GET","/me",token,expected=401)
        with connect(self.database) as db:
            for table,column in (("users","id"),("posts","author"),("sessions","user_id"),("support","owner"),
                                 ("suspensions","user_id"),("profile_links","owner")):
                self.assertFalse(db.execute(f"SELECT 1 FROM {table} WHERE {column}=?",(aid,)).fetchone())

    def test_29_legacy_media_quarantined_once_without_forging_consent(self):
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/"old.sqlite3"
            db=connect(path)
            db.executescript(Path(__file__).with_name("schema.sql").read_text())
            db.execute("INSERT INTO users(email,name,password,recovery) VALUES('old@example.test','旧账号','dummy','dummy')")
            db.execute("INSERT INTO posts(author,body,visibility,created) VALUES(1,'旧图片','public',?)",(now(),))
            db.execute("INSERT INTO images VALUES(1,'image/png',?)",(base64.b64decode(PIXEL),))
            db.close()
            initialize(path)
            with connect(path) as db:
                item=db.execute("SELECT review_status FROM posts WHERE id=1").fetchone()
                self.assertEqual(item[0],"pending")
                self.assertFalse(db.execute("SELECT 1 FROM agreement_receipts").fetchone())
                db.execute("BEGIN IMMEDIATE")
                review(db,"post",1,"approve","已检查旧素材")
            initialize(path)
            with connect(path) as db:
                self.assertEqual(db.execute("SELECT review_status FROM posts WHERE id=1").fetchone()[0],"published")

    def test_30_consent_escalation_and_objectionable_text(self):
        sign={"name":"注册回执","email":uuid4().hex+"@example.test","password":"local_pass1234",
              "termsVersion":"2026-12-17.3","privacyVersion":"2026-12-17.3"}
        account=self.call("POST","/auth/register",body=sign)
        token=account["token"]
        self.call("POST","/posts",token,{"text":"ＫＩＬＬ  ＹＯＵＲＳＥＬＦ","requestId":"filter","visibility":"public"},422)
        self.publish(token,"How to upskill yourself in photography")
        self.call("PATCH","/me",token,{"name":"拒绝","bio":"刷 单 返 利"},422)
        rid=self.call("POST","/me/support",token,{"text":"测试值班提醒"})["id"]
        with connect(self.database) as db:
            receipt=db.execute("SELECT * FROM agreement_receipts WHERE owner=?",(account["user"]["id"],)).fetchone()
            self.assertEqual((receipt["terms_version"],receipt["privacy_version"]),("2026-12-17.3","2026-12-17.3"))
            db.execute("UPDATE support SET created=? WHERE id=?",(now()-25*3600,rid))
            queue=work_queue(db,24)
            self.assertTrue(any(i["kind"]=="support" and str(i["id"])==rid and i["overdue"] for i in queue))
        command=[sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database),"queue","--check-overdue"]
        check=subprocess.run(command,capture_output=True)
        self.assertEqual(check.returncode,2)
        self.assertNotIn("测试值班提醒",check.stdout.decode())
        self.call("DELETE","/me",token,{"password":"local_pass1234"})
        with connect(self.database) as db:
            self.assertFalse(db.execute("SELECT 1 FROM agreement_receipts WHERE owner=?",(account["user"]["id"],)).fetchone())

    def test_31_report_profile_requires_live_context_and_preserves_newer_edits(self):
        a,b,c=self.account("共享资料"),self.account("资料阅读者"),self.account("无关账号")
        x,y,uid=a["token"],b["token"],a["user"]["id"]
        self.call("PATCH","/me",x,{"name":"初次资料","bio":"提交复核的简介","city":"Berlin","website":"https://review.example.org"})
        link=self.call("POST","/me/profile-link",x,{})["token"]
        body={"userId":uid,"profileToken":link,"reason":"请核对这个主页的公开资料"}
        self.call("POST","/reports",y,{**body,"userId":c["user"]["id"]},404)
        self.call("POST","/reports",y,{"userId":uid,"reason":"没有来源"},404)
        rid=self.call("POST","/reports",y,body)["id"]
        self.assertEqual(self.call("POST","/reports",y,body)["id"],rid)
        self.call("PATCH","/me",x,{"name":"更新后保留的名称","bio":"提交复核的简介","city":"London"})
        with connect(self.database) as db:
            db.execute("BEGIN IMMEDIATE")
            resolve_report(db,int(rid),"remove","已经复核原资料并清理违规部分。")
        me=self.call("GET","/me",x)
        self.assertEqual((me["name"],me["bio"],me["city"],me["website"]),("更新后保留的名称","","London",""))
        self.call("POST","/blocks",x,{"userId":b["user"]["id"]})
        self.call("POST","/reports",y,body,404)
        self.call("DELETE","/blocks/"+b["user"]["id"],x)
        self.call("DELETE","/me/profile-link",x)
        self.call("POST","/reports",y,body,404)
        unrelated=self.publish(c["token"])["id"]
        self.call("POST","/reports",y,{"userId":uid,"reason":"无关帖子","postId":unrelated},404)
        self.comment(x,unrelated)
        self.assertIn("id",self.call("POST","/reports",y,{"userId":uid,"reason":"评论中的主页","postId":unrelated}))
        self.call("DELETE","/me",x,{"password":"local_pass1234"})
        with connect(self.database) as db:
            self.assertFalse(db.execute("SELECT 1 FROM profile_reports WHERE subject=?",(uid,)).fetchone())

    def test_32_shared_art_seed_resumes_after_review_and_remains_idempotent(self):
        from contextlib import redirect_stdout
        import seed
        with tempfile.TemporaryDirectory() as folder, patch.object(seed,"SERVICE",Path(folder)):
            message=io.StringIO()
            with redirect_stdout(message):
                seed.seed(self.server.server_port)
            self.assertIn("已送审",message.getvalue())
            with connect(self.database) as db:
                items=db.execute("SELECT p.id,p.review_status FROM posts p JOIN users u ON u.id=p.author "
                                 "WHERE u.email IN ('walk-a@catsdogs.example','walk-b@catsdogs.example')").fetchall()
                self.assertEqual(len(items),3)
                for item in items:
                    self.assertEqual(item["review_status"],"pending")
                    self.review_fixture("post",item["id"])
            with redirect_stdout(io.StringIO()):
                seed.seed(self.server.server_port)
                seed.seed(self.server.server_port)
            with connect(self.database) as db:
                self.assertEqual(db.execute("SELECT count(*) FROM comments c JOIN users u ON u.id=c.author "
                    "WHERE u.email IN ('walk-a@catsdogs.example','walk-b@catsdogs.example')").fetchone()[0],2)
                self.assertEqual(db.execute("SELECT count(*) FROM posts p JOIN users u ON u.id=p.author "
                    "WHERE u.email IN ('walk-a@catsdogs.example','walk-b@catsdogs.example')").fetchone()[0],3)


    def open_reader(self, path, expected=200, method="GET"):
        req = Request(self.base.removesuffix("/v1")+path, method=method)
        try:
            response = urlopen(req, timeout=5)
        except HTTPError as exc:
            response = exc
        with response:
            raw = response.read()
            self.assertEqual(response.status, expected, raw[:100])
            self.assertEqual(response.headers["Cache-Control"],"no-store")
            if expected == 200:
                self.assertEqual(response.headers["Referrer-Policy"],"no-referrer")
                self.assertIn("noindex",response.headers["X-Robots-Tag"])
                self.assertIn("frame-ancestors 'none'", response.headers["Content-Security-Policy"])
            return raw

    def test_share_html_safe_anonymous_and_edition_bound(self):
        author = self.account("网页猫")
        token = author["token"]
        self.call("PATCH","/me",token,{"bio":"不展示的简介"})
        body = '周末"><script>alert(1)</script> & https://example.org'
        item = self.publish(token,body,deviceModel="Pixel 9a",locationCity="匿名城市")
        path = "/posts/"+item["id"]
        share = path+"/share-link"
        payload = {"version":item["version"]}
        self.call("POST",share,body=payload,expected=401)
        for bad in ({},{"version":True},{**payload,"secret":"x"},{**payload,"cover":"bad"}):
            self.call("POST",share,token,bad,400)
        self.call("POST",share,token,{"version":3},409)
        before = self.call("GET","/revision",token)
        link = self.call("POST",share,token,payload)["url"]
        self.assertRegex(link,r"^/p/[0-9a-f]{32}$")
        self.assertEqual(self.call("POST",share,token,payload)["url"],link)
        self.assertEqual(self.call("GET","/revision",token),before)
        page = json.loads(self.open_reader(link+".json"))
        self.assertEqual(page,{"post":int(item["id"]), "name":"网页猫",
                               "created":item["createdAt"]*1000, "text":body})
        html = self.open_reader(link).decode()
        self.assertEqual(html,self.open_reader(link+"/").decode())
        self.assertIn('property="og:description"',html)
        self.assertIn("&quot;&gt;&lt;script&gt;",html)
        for private in ("<script>alert", "不展示的简介", "匿名城市", "Pixel 9a", token, author["user"]["email"]):
            self.assertNotIn(private,html)
        self.assertEqual(self.open_reader(link,method="HEAD"),b"")
        for target in (link+"/card.jpg", "/p/", "/p/"+item["id"], "/p/"+("0"*32), link+"/../reader.js"):
            self.open_reader(target,404)
        for asset in ("/reader.js","/reader.css"):
            self.assertGreater(len(self.open_reader(asset)),100)
        self.open_reader(link,404,method="POST")
        self.call("PATCH",path,token,{**payload,"text":"改过的帖子","requestId":uuid4().hex,"visibility":"public"})
        withdrawn = self.open_reader(link,404).decode()
        self.assertIn("/reader.js",withdrawn)
        self.assertNotIn("og:description",withdrawn)
        self.call("POST",share,token,payload,409)
        replacement = self.call("POST",share,token,{"version":2})["url"]
        self.assertNotEqual(link,replacement)
        self.call("DELETE",path,token)
        self.open_reader(replacement+".json",404)

    def test_share_repost_uses_original_and_obeys_privacy(self):
        x,y = (self.account(name)["token"] for name in ("链接原作者","链接转发者"))
        original = self.publish(x,"夜行")
        path = "/posts/"+original["id"]
        repost = self.call("POST",path+"/repost",y,{"text":"推荐","requestId":"forward-post"})
        share = "/posts/"+repost["id"]+"/share-link"
        link = self.call("POST",share,y,{"version":1})["url"]
        data = json.loads(self.open_reader(link+".json"))
        self.assertEqual(data,{"post":int(repost["id"]), "name":"链接原作者", "by":"链接转发者",
                               "text":"夜行", "note":"推荐","created":original["createdAt"]*1000})
        self.call("PATCH",path,x,{"visibility":"private"})
        self.call("POST",share,y,{"version":1},404)
        self.call("POST",path+"/share-link",x,{"version":2},403)
        self.open_reader(link,404)
        self.call("PATCH",path,x,{"visibility":"public"})
        self.open_reader(link+".json",404)
        new_link = self.call("POST",share,y,{"version":1})["url"]
        self.assertNotEqual(link,new_link)
        self.call("DELETE","/me",x,{"password":"local_pass1234"})
        self.open_reader(new_link,404)

    @unittest.skipIf(Image is None, "Pillow required for watermarked public cards")
    def test_share_only_approved_photos_and_recheck_policy(self):
        author = self.account("ShareAuthor")
        token = author["token"]
        article = self.publish(token,"原文",kind="long",articleTitle="走过海岸",articleLead="出发",
                               attachments=[{"kind":"image","dataBase64":PIXEL}],mediaParagraphs=[])
        share = "/posts/"+article["id"]+"/share-link"
        # This untrusted client JPEG must never be returned to readers.
        card = io.BytesIO()
        Image.new("RGB",(700,400),"red").save(card,"JPEG",comment=b"private")
        fields = {"version":1, "cover":base64.b64encode(card.getvalue()).decode()}
        self.call("POST",share,token,fields,409)
        self.review_fixture("post",article["id"])
        self.call("POST",share,token,{**fields,"cover":"a"*175000},400)
        self.call("POST",share,token,{**fields,"cover":"a"*200000},413)
        with patch.dict("os.environ", {"CATS_DOGS_PUBLIC_ORIGIN":"https://reader.example.test"}):
            link = self.call("POST",share,token,fields)["url"]
            html = self.open_reader(link).decode()
            self.assertIn("https://reader.example.test"+link+"/card.jpg",html)
        data = json.loads(self.open_reader(link+".json"))
        self.assertEqual((data["title"], data["lead"]),("走过海岸","出发"))
        preview = self.open_reader(link+"/card.jpg")
        self.assertEqual(preview,base64.b64decode(data["cover"]))
        self.assertNotIn(b"private",preview)
        self.assertNotEqual(preview,card.getvalue())
        self.assertNotEqual(preview,base64.b64decode(PIXEL))
        self.assertLessEqual(len(preview),128*1024)
        with Image.open(io.BytesIO(preview)) as img:
            self.assertEqual(img.format,"JPEG")
            self.assertFalse(img.getexif())
            self.assertLess(img.crop((img.width//2,0,img.width,100)).getextrema()[0][0],140)
        self.call("PATCH","/me",token,{"name":"EditedShareAuthor"})
        self.open_reader(link+"/card.jpg",404)
        self.assertEqual(self.call("POST",share,token,fields)["url"],link)
        self.assertNotEqual(self.open_reader(link+"/card.jpg"),preview)
        with connect(self.database) as db:
            db.execute("UPDATE post_attachments SET label='ai_generated',inspection='iptc' WHERE post=?",(article["id"],))
        self.call("POST",share,token,fields,422)
        for suffix in ("",".json","/card.jpg"):
            self.open_reader(link+suffix,404)

    def test_share_blocked_and_suspended_users(self):
        a,b = (self.account(name) for name in ("云朵猫","云朵犬"))
        item = self.publish(a["token"],"测试公开访问")
        path = "/posts/"+item["id"]+"/share-link"
        link = self.call("POST",path,b["token"],{"version":1})["url"]
        self.call("POST","/blocks",a["token"],{"userId":b["user"]["id"]})
        self.call("POST",path,b["token"],{"version":1},404)
        with connect(self.database) as db:
            suspend(db,int(a["user"]["id"]),"测试停用")
        self.open_reader(link,404)
        self.open_reader(link+".json",404)

    def test_share_never_exposes_video_or_its_thumbnail(self):
        token = self.account("视频链接")["token"]
        video = (Path(__file__).with_name("test_media")/"coast.mp4").read_bytes()
        item = self.publish(token,"",videoBase64=base64.b64encode(video).decode())
        self.review_fixture("post",item["id"])
        path = "/posts/"+item["id"]+"/share-link"
        link = self.call("POST",path,token,{"version":1})["url"]
        self.assertEqual(set(json.loads(self.open_reader(link+".json"))),{"post","name","created","text"})
        self.assertNotIn("/v1/media/",self.open_reader(link).decode())
        self.open_reader(link+"/card.jpg",404)
        self.call("GET",item["videoPath"][3:],expected=401)
        self.call("GET",item["thumbnailPath"][3:],expected=401)
        self.call("POST",path,token,{"version":1, "cover":"/9j//9k="},400)

if __name__ == "__main__":
    unittest.main(verbosity=2)
