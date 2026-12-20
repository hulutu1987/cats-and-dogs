"""Account and publication migrations using temporary SQLite databases only."""
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import gzip
from io import BytesIO
import json
from pathlib import Path
import tempfile
import threading
import unittest
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

import editor
import test_service
from moderate import resolve_report
from previews import Image
from profiles import available_name, edit_profile
from server import Server
from storage import connect, initialize, now


class ProfileUpdates(unittest.TestCase):
    account = test_service.MobileServiceTests.account
    call = test_service.MobileServiceTests.call

    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.database = Path(work.name) / "profiles.sqlite3"
        initialize(self.database)
        self.server = Server(("127.0.0.1",0),self.database)
        worker = threading.Thread(target=self.server.serve_forever,args=(.02,),daemon=True)
        worker.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(self.server.shutdown)
        self.base = f"http://127.0.0.1:{self.server.server_port}/v1"
        self.owner = self.account("  PeT   Cloud  ")["token"]
        self.peer = self.account("山茶")["token"]

    def available(self, token, name):
        return self.call("GET","/me/name-availability?"+urlencode({"name":name}),token)["available"]

    def test_avatar_presets_registration_partial_update_clear_and_ownership(self):
        body = {"name":"橘子","email":"orange@example.test","password":"local_pass1234","avatar":"cat_10"}
        account = self.call("POST","/auth/register",body=body)
        me = account["token"]
        self.assertEqual(account["user"]["avatar"],"cat_10")
        self.call("PATCH","/me",me,{"bio":"一起散步","city":"杭州","website":"https://example.test/"})
        before = self.call("GET","/me",me)
        self.assertEqual(before["avatar"],"cat_10")
        for species in ("cat", "dog"):
            for number in range(1,11):
                avatar = f"{species}_{number:02}"
                after = self.call("PATCH","/me",me,{"avatar":avatar})
                self.assertEqual(after["avatar"],avatar)
                for field in ("name","bio","city","website","petAffinity"):
                    self.assertEqual(after[field],before[field])
        self.assertGreater(after["revision"],before["revision"])
        self.call("PATCH","/me",self.peer,{"userId":after["id"],"avatar":"dog_02"},400)
        self.call("PATCH","/me",body={"avatar":"cat_01"},expected=401)
        again = self.call("POST","/auth/login",body={**body,"avatar":"dog_01"})
        self.assertEqual(again["user"]["avatar"],"dog_10")
        cleared = self.call("PATCH","/me",again["token"],{"avatar":""})
        self.assertNotIn("avatar",cleared)
        self.assertNotIn("avatar",self.call("GET","/me",again["token"]))

    @unittest.skipUnless(Image, "requires the service media runtime")
    def test_avatar_photo_privacy_and_size_boundary(self):
        def jpeg(size=(256,256), **params):
            output = BytesIO()
            Image.new("RGB",size,(33,96,77)).save(output,"JPEG",**params)
            return output.getvalue()
        def encoded(data):
            return "jpeg:"+base64.b64encode(data).decode("ascii")
        photo = jpeg()
        # Legal JPEG marker fill bytes exercise even JSON encoders that
        # escape every slash, including the unauthenticated register route.
        full = photo[:2]+b"\xff"*(49152-len(photo))+photo[2:]
        scan = photo.index(b"\xff\xda")
        start = scan+2+int.from_bytes(photo[scan+2:scan+4],"big")
        choice = encoded(full)
        body = {"name":"豆豆","email":"bean@example.test","password":"local_pass1234","avatar":choice}
        invalid = (None, True, 1, {}, "cat_00", "cat_1", "dog_11", "dog_10 ", "CAT_02", "fox_02",
                   "https://outside.example/photo.jpg", "jpeg:", "jpeg:not_base64!", encoded(b"abc"),
                   encoded(photo)+"\n", encoded(photo[:-2]), encoded(photo[:start]+b"\xff\xd9"),
                   encoded(photo+b"secret"), encoded(full+b"x"),
                   encoded(jpeg((255,256))), encoded(jpeg(comment=b"private")),
                   encoded(jpeg(exif=b"Exif\x00\x00private")), encoded(jpeg(icc_profile=b"private")),
                   encoded(photo[:-2]+b"\xff\xfe\x00\x08secret\xff\xd9"))
        self.call("POST","/auth/register",body={**body,"avatar":encoded(photo+b"extra")},expected=400)
        account = self.call("POST","/auth/register",body=body)
        me = account["token"]
        self.assertEqual(account["user"]["avatar"],choice)
        before = self.call("GET","/me",me)
        for bad in invalid:
            self.call("PATCH","/me",me,{"avatar":bad,"bio":"修改应回滚"},400)
        self.assertEqual(self.call("GET","/me",me),before)
        self.call("PATCH","/me",me,{"avatar":encoded(jpeg(progressive=True))})
        self.assertEqual(self.call("PATCH","/me",me,{"avatar":choice})["avatar"],choice)
        self.call("PATCH","/me",body={"avatar":choice},expected=401)
        token = self.call("POST","/me/profile-link",me,{})["token"]
        self.assertEqual(self.call("GET","/profiles/"+token,self.peer)["avatar"],choice)
        self.call("POST","/blocks",self.peer,{"userId":account["user"]["id"]})
        self.call("GET","/profiles/"+token,self.peer,expected=404)
        self.assertNotIn("avatar",self.call("GET","/blocks",self.peer)["items"][0])

    @unittest.skipUnless(Image, "requires the service media runtime")
    def test_repeated_photo_avatars_compressed_only_when_requested(self):
        raw = BytesIO()
        Image.new("RGB",(256,256),(34,77,122)).save(raw,"JPEG")
        avatar = "jpeg:"+base64.b64encode(raw.getvalue()).decode("ascii")
        self.call("PATCH","/me",self.owner,{"avatar":avatar})
        for _ in range(2):
            test_service.MobileServiceTests.publish(self,self.owner)
        for encoding, compressed in (("gzip, deflate",True),("gzip;q=0",False),("identity",False)):
            req = Request(self.base+"/posts",headers={"Authorization":"Bearer "+self.peer,"Accept-Encoding":encoding})
            with urlopen(req,timeout=5) as response:
                payload = response.read()
                self.assertEqual(response.headers.get("Vary"),"Accept-Encoding")
                self.assertEqual(response.headers.get("Content-Encoding"),"gzip" if compressed else None)
                if compressed:
                    expanded = gzip.decompress(payload)
                    self.assertLess(len(payload),len(expanded))
                    payload = expanded
                self.assertEqual([p["authorAvatar"] for p in json.loads(payload)["items"]],[avatar,avatar])

    def test_avatar_projections_follow_current_profile_and_visibility(self):
        owner = self.call("PATCH","/me",self.owner,{"avatar":"cat_01"})
        self.call("PATCH","/me",self.peer,{"avatar":"dog_09"})
        post = test_service.MobileServiceTests.publish(self,self.owner)
        self.assertEqual(post["authorAvatar"],"cat_01")
        path = "/posts/"+post["id"]
        account = "/users/"+owner["id"]
        self.call("PUT",account+"/follow",self.peer,{"postId":post["id"]})
        self.assertEqual(self.call("GET","/me/followers",self.owner)["items"][0]["avatar"],"dog_09")
        comment = test_service.MobileServiceTests.comment(self,self.peer,post["id"])
        self.assertEqual(comment["authorAvatar"],"dog_09")
        repost = self.call("POST",path+"/repost",self.peer,{"requestId":"avatar-repost"})
        self.assertEqual((repost["authorAvatar"],repost["originalAuthorAvatar"]),("dog_09","cat_01"))
        self.call("PATCH","/me",self.owner,{"avatar":"dog_10"})
        self.call("PATCH","/me",self.peer,{"avatar":"cat_07"})
        self.assertEqual(self.call("GET",account,self.peer)["avatar"],"dog_10")
        self.assertEqual(self.call("GET","/me/following",self.peer)["items"][0]["avatar"],"dog_10")
        self.assertEqual(self.call("GET","/posts",self.peer)["homeUpdates"][0]["authorAvatar"],"dog_10")
        self.assertEqual(self.call("GET","/posts/"+repost["id"],self.owner)["originalAuthorAvatar"],"dog_10")
        detail = self.call("GET",path+"/detail",self.peer)
        self.assertEqual(detail["post"]["authorAvatar"],"dog_10")
        self.assertEqual(detail["comments"]["items"][0]["authorAvatar"],"cat_07")
        notices = self.call("GET","/notifications",self.owner)["items"]
        self.assertEqual([n["actorAvatar"] for n in notices],["cat_07","cat_07"])
        link = self.call("POST",path+"/share-link",self.owner,{"version":post["version"]})["url"]
        for suffix in ("",".json"):
            public = test_service.MobileServiceTests.open_reader(self,link+suffix)
            self.assertNotIn(b"dog_10",public)
        self.call("POST","/blocks",self.peer,{"userId":owner["id"]})
        self.call("GET",path,self.peer,expected=404)
        self.assertEqual(self.call("GET","/notifications",self.owner)["items"],[])

    def test_report_removes_only_matching_avatar(self):
        uid = self.call("PATCH","/me",self.owner,{"avatar":"cat_02"})["id"]
        token = self.call("POST","/me/profile-link",self.owner,{})["token"]
        for replace in (True, False):
            ticket = self.call("POST","/reports",self.peer,
                               {"userId":uid,"profileToken":token,"reason":"请核对头像"})
            if replace:
                self.call("PATCH","/me",self.owner,{"avatar":"dog_04"})
            with closing(connect(self.database)) as db:
                db.execute("BEGIN IMMEDIATE")
                resolve_report(db, ticket["id"], "remove", "复核后移除举报时的公开资料")
                db.commit()
            profile = self.call("GET","/me",self.owner)
            self.assertEqual(profile.get("avatar"),"dog_04" if replace else None)

    def test_nickname_collision_from_registration_or_edit_and_release(self):
        self.assertEqual(self.call("GET","/me",self.owner)["name"],"PeT Cloud")
        self.assertTrue(self.available(self.owner,"pet cloud"))
        self.assertFalse(self.available(self.peer,"  PET    cLoud "))
        err = self.call("POST","/auth/register",body={"name":"pet cloud","email":"third@example.test",
                                                    "password":"local_pass1234"},expected=409)
        self.assertEqual(err["error"],"nickname_taken")
        err = self.call("PATCH","/me",self.peer,{"name":"PET cloud","bio":"collision"},409)
        self.assertEqual(err["error"],"nickname_taken")
        self.assertEqual(self.call("GET","/me",self.peer)["bio"],"")
        self.call("PATCH","/me",self.owner,{"name":"新昵称"})
        self.assertTrue(self.available(self.peer,"pet cloud"))
        self.call("PATCH","/me",self.peer,{"name":"pet cloud"})
        self.assertFalse(self.available(self.owner,"pet cloud"))
        self.call("DELETE","/me",self.peer,{"password":"local_pass1234"})
        self.assertTrue(self.available(self.owner,"pet cloud"))

    def test_concurrent_edits_duplicate_rejected_after_availability_check(self):
        for token in (self.owner, self.peer):
            self.assertTrue(self.available(token,"One"))
        barrier = threading.Barrier(2)
        def save(token):
            req = Request(self.base+"/me",data=b'{"name":"One"}',method="PATCH",
                          headers={"Authorization":"Bearer "+token,"Content-Type":"application/json"})
            barrier.wait(timeout=3)
            try:
                with urlopen(req,timeout=5) as response: return response.status,json.load(response)["name"]
            except HTTPError as error:
                return error.status,json.load(error)["error"]
        with ThreadPoolExecutor(2) as pool: results=sorted(pool.map(save,(self.owner,self.peer)))
        self.assertEqual(results,[(200,"One"),(409,"nickname_taken")])

    def test_profile_projection_partial_edits_and_invalid_values(self):
        data = {"name":"海边散步","bio":"公园和大海。","website":"https://example.test/albums?t=1","city":"Baghdad"}
        updated = self.call("PATCH","/me",self.owner,data)
        link = self.call("POST","/me/profile-link",self.owner,{})["token"]
        public = self.call("GET","/profiles/"+link,self.peer)
        self.assertFalse({"email","name_key","petAffinity","profileLink","balance"} & public.keys())
        for field in data:
            self.assertEqual((updated[field],public[field]),(data[field],data[field]))
        before_invalid = self.call("GET","/me",self.owner)
        for value in ("", "a"*41,"\t","abc\nabc","a.b","#a","[a]","a$","a/b","a\x7f"):
            self.call("PATCH","/me",self.owner,{"name":value},400)
        for value in ("javascript:1","http://example.test","https:///invalid","https://a\\b.example",
                      "https://ab c", "https://user:pass@example.test","https://example.test:65536",
                      "https://example.test/"+"a"*200):
            self.call("PATCH","/me",self.owner,{"website":value},400)
        for field in ({"bio":"x"*301},{"city":"x"*61},{"city":"b\na"},{"unknown":"value"}):
            self.call("PATCH","/me",self.owner,field,400)
        self.assertEqual(self.call("GET","/me",self.owner),before_invalid)
        self.call("PATCH","/me",self.owner,{"bio":"再见"})
        changed = self.call("GET","/profiles/"+link,self.peer)
        self.assertEqual((changed["city"],changed["website"],changed["bio"]),(data["city"],data["website"],"再见"))
        self.call("PATCH","/me",self.owner,{"city":"","website":""})
        visible = self.call("GET","/profiles/"+link,self.peer)
        self.assertEqual((visible["city"],visible["website"]),("",""))


class UpgradeAccounts(unittest.TestCase):
    def test_avatar_migration_preserves_old_accounts_and_later_choices(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"profile.sqlite3"
            with closing(connect(path)) as db:
                db.executescript("""
                    CREATE TABLE users(id INTEGER PRIMARY KEY AUTOINCREMENT, email TEXT NOT NULL UNIQUE,
                        name TEXT NOT NULL, bio TEXT NOT NULL DEFAULT '', password TEXT NOT NULL, recovery TEXT NOT NULL);
                    INSERT INTO users(email,name,password,recovery) VALUES('old@example.test','老用户','x','x');
                """)
            initialize(path)
            with closing(connect(path)) as db:
                self.assertEqual(tuple(db.execute("SELECT name,avatar FROM users").fetchone()), ("老用户",""))
                edit_profile(db,1,{"avatar":"cat_03"})
            initialize(path)
            with closing(connect(path)) as db:
                self.assertEqual(tuple(db.execute("SELECT name,avatar FROM users").fetchone()), ("老用户","cat_03"))

    def test_historical_publications_and_duplicate_names_survive_repeated_upgrade(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"before.sqlite3"
            initialize(path)
            with closing(connect(path)) as db:
                db.executescript("""
                    DELETE FROM migrations WHERE name='publishing_limits_v2';
                    DROP TABLE post_publications;
                    CREATE TABLE post_publications (
                        post_id INTEGER PRIMARY KEY, owner INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
                        published_at INTEGER NOT NULL, counts_quota INTEGER NOT NULL, long_paid INTEGER NOT NULL DEFAULT 0);
                    INSERT INTO users(email,name,password,recovery) VALUES('one@example.test','Sea  Shell','x','x');
                    INSERT INTO users(email,name,password,recovery) VALUES('two@example.test','sea shell','x','x');
                """)
                db.executemany("INSERT INTO post_publications VALUES(?,1,?,?,?)",
                               [(1,now(),1,0),(2,now(),0,1)])
            initialize(path)
            initialize(path)
            with closing(connect(path)) as db:
                self.assertEqual(editor.quote(db,1,"standard")["remaining"],2)
                self.assertEqual(editor.quote(db,1,"long")["remaining"],0)
                self.assertEqual(db.execute("SELECT count(*) FROM post_publications_legacy").fetchone()[0],2)
                self.assertEqual([u[0] for u in db.execute("SELECT name FROM users ORDER BY id")],["Sea  Shell","sea shell"])
                self.assertFalse(available_name(db,"sea shell"))
                edit_profile(db,1,{"bio":"新简介"})
                edit_profile(db,2,{"name":"new shell"})
                self.assertFalse(available_name(db,"sea shell"))
                edit_profile(db,1,{"name":"new star"})
                self.assertTrue(available_name(db,"sea shell"))
                self.assertEqual(db.execute("PRAGMA foreign_key_check").fetchall(),[])

    def test_environment_guard_and_no_new_payment_tables(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/"before.sqlite3"
            initialize(path)
            with closing(connect(path)) as db:
                tables={r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                self.assertFalse(tables & {"wallet_entries","wallet_store","apple_notifications","apple_accounts","apple_transactions"})
            with self.assertRaises(ValueError): initialize(path,"production")
            with closing(connect(path)) as db:
                db.executescript("""
                    DROP TABLE service_environment;
                    CREATE TABLE wallet_store(id INTEGER PRIMARY KEY,environment TEXT NOT NULL);
                    INSERT INTO wallet_store VALUES(1,'sandbox');
                """)
            for role in ("development","production"):
                with self.assertRaises(ValueError): initialize(path,role)
