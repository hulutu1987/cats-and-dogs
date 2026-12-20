"""HTTP and durable-state regressions for editing, ordered attachments and publishing limits."""
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.request import Request, urlopen
from uuid import uuid4

import editor
import provenance
import test_service
from media_privacy import distributable
from moderate import resolve_report
from moderation import review
from server import Server
from storage import connect, initialize
from test_media_privacy import ASSETS, XMP, marked_png, movie_box


def encoded(data):
    return base64.b64encode(data).decode()


def photo(color, **options):
    from PIL import Image
    stream = io.BytesIO()
    Image.new("RGB", (64, 32), color).save(stream, **options)
    return encoded(stream.getvalue())


class PostEditorTests(unittest.TestCase):
    call = test_service.MobileServiceTests.call
    account = test_service.MobileServiceTests.account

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
        cls.thread.join()
        cls.server.server_close()
        cls.directory.cleanup()

    def setUp(self):
        with self.server.auth_lock: self.server.attempts.clear()
        self.author = self.account("安安"+uuid4().hex[:10])["token"]
        self.viewer = self.account("林子"+uuid4().hex[:10])["token"]

    def body(self,**fields):
        if fields.get("kind")=="long" and "version" not in fields:
            fields.setdefault("articleTitle","海岸手记")
            fields.setdefault("articleLead","沿岸出发。")
            if "attachments" not in fields:
                fields.setdefault("imageBase64",test_service.PIXEL)
        return {"text":"路过的海岸","visibility":"public","requestId":uuid4().hex,**fields}

    def quote(self, kind="standard", row=None):
        body={"kind":kind}
        if row: body.update(postId=row["id"],version=row["version"])
        return self.call("POST","/posts/quote",self.author,body)

    def body_for_patch(self,post,**fields):
        return self.body(version=post["version"],**fields)

    def assert_prohibited(self, method, path, token, body, index=None):
        # Only this test writes to this DB. No commit may change posts, media, receipts,
        # the publication counter, topic index, or notifications on a rejection.
        with closing(connect(self.database)) as observer:
            before = observer.execute("PRAGMA data_version").fetchone()[0]
            result = self.call(method, path, token, body, 422)
            self.assertEqual(observer.execute("PRAGMA data_version").fetchone()[0], before)
        self.assertEqual(result["error"], "ai_media_prohibited")
        self.assertIn("AI", result["message"])
        if index is not None:
            self.assertEqual(result["attachmentIndex"], index)

    def test_post_origin_is_scoped_to_its_author_and_original_publication(self):
        origin = {"deviceModel": "QA Phone 📱", "locationCity": "Frankfurt am Main"}
        body = self.body(**origin)
        post = self.call("POST", "/posts", self.author, body)
        post_id = post["id"]
        path = "/posts/" + post_id
        self.assertEqual(self.call("POST", "/posts", self.author, body), post)
        self.call("POST", "/posts", self.author, {**body, "locationCity": "Berlin"}, 409)
        for key, value in origin.items():
            self.assertEqual(post[key], value)
        edited = self.call("PATCH", path, self.author, self.body_for_patch(post, text="QA origin"))
        self.assertEqual(edited["createdAt"], post["createdAt"])
        self.call("PATCH", path, self.author, self.body_for_patch(edited, locationCity="Berlin"), 400)
        for route, who in ((path, self.viewer), ("/posts?q=origin", self.viewer), ("/me/posts", self.author),
                           ("/users/" + post["authorId"] + "/posts?postId=" + post_id, self.viewer)):
            result = self.call("GET", route, who)
            show = next(p for p in result["items"] if p["id"] == post_id) if "items" in result else result
            self.assertEqual({k: show[k] for k in origin}, origin)
            self.assertEqual(show["createdAt"], post["createdAt"])
        repost = self.call("POST", path + "/repost", self.viewer, {"requestId": uuid4().hex, "deviceModel": "Reader Phone"})
        self.assertEqual(repost["deviceModel"], "Reader Phone")
        self.assertNotIn("locationCity", repost)
        self.call("PATCH", path, self.author, {"visibility": "private"})
        self.call("GET", path, self.viewer, expected=404)
        self.call("GET", "/posts/" + repost["id"], self.viewer, expected=404)

    def test_post_origin_rejects_precise_fields_and_invalid_labels_before_publishing(self):
        for key, value in (("latitude", 50), ("coordinates", [50, 8]), ("address", "Test street"),
                           ("deviceModel", 42), ("locationCity", None), ("locationCity", "　 "),
                           ("deviceModel", "x\x00"), ("locationCity", "x\ny"), ("locationCity", "\u200b"),
                           ("locationCity", "\u2028"), ("deviceModel", "📱"*81)):
            with self.subTest(key=key, value=repr(value)):
                self.call("POST", "/posts", self.author, self.body(**{key: value}), 400)
        from urllib.error import HTTPError
        req = Request(self.base + "/posts", data=json.dumps(self.body(locationCity="\ud800")).encode("ascii"),
                      headers={"Authorization": "Bearer " + self.author, "Content-Type": "application/json"})
        with self.assertRaises(HTTPError) as rejected:
            urlopen(req)
        self.assertEqual(rejected.exception.code, 400)
        rejected.exception.close()
        self.assertEqual(self.quote()["remaining"], 3)
        model = "📱" * 80
        post = self.call("POST", "/posts", self.author, self.body(deviceModel=model))
        self.assertEqual(post["deviceModel"], model)
        self.assertNotIn("locationCity", post)
        self.call("POST", "/posts/" + post["id"] + "/comments", self.viewer,
                  {"requestId": uuid4().hex, "text": "测试", "locationCity": "Berlin"}, 400)
        self.call("POST", "/posts/" + post["id"] + "/repost", self.viewer,
                  {"requestId": uuid4().hex, "locationCity": "\n"}, 400)

    def test_upgrade_preserves_posts_without_backfilling_origin(self):
        from storage import fetch_post, post_json
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "older.sqlite3"
            initialize(path)
            with closing(connect(path)) as db:
                db.execute("ALTER TABLE posts DROP COLUMN device_model")
                db.execute("ALTER TABLE posts DROP COLUMN location_city")
                db.execute("DELETE FROM migrations WHERE name='post_origin_v1'")
                db.execute("INSERT INTO users(email,name,password,recovery) VALUES('old@example.test','作者','x','x')")
                db.execute("INSERT INTO posts(author,body,visibility,created) VALUES(1,'旧帖','public',1)")
            initialize(path)
            initialize(path)
            with closing(connect(path)) as db:
                result = post_json(fetch_post(db, 1, 1))
                self.assertEqual(result["text"], "旧帖")
                self.assertTrue({"deviceModel", "locationCity"}.isdisjoint(result))
                self.assertEqual(result["createdAt"], 1)

    def test_daily_three_and_one_weekly_without_carry_over(self):
        from datetime import datetime, timezone
        sunday = int(datetime(2026,12,20,23,59,59,tzinfo=timezone.utc).timestamp())
        with patch.object(editor,"now",return_value=sunday):
            self.assertEqual(self.quote(),{"kind":"standard","period":"day","limit":3,"remaining":3,
                                          "allowed":True,"resetAt":sunday+1})
            self.assertEqual(self.quote("long"),{"kind":"long","period":"week","limit":1,"remaining":1,
                                                "allowed":True,"resetAt":sunday+1})
            for i in range(3):
                self.call("POST","/posts",self.author,self.body(visibility="private" if i==0 else "public"))
            self.assertFalse(self.quote()["allowed"])
            self.assertEqual(self.quote()["remaining"],0)
            self.assertEqual(self.call("POST","/posts",self.author,self.body(),429)["error"],"quota_exhausted")
            weekly = self.call("POST","/posts",self.author,self.body(kind="long",text="海"*20000))
            self.assertFalse(self.quote("long")["allowed"])
            self.assertEqual(self.call("POST","/posts",self.author,self.body(kind="long"),429)["error"],"quota_exhausted")
            self.assertTrue(self.quote("long",weekly)["allowed"])
            self.assertEqual(self.quote("long",weekly)["remaining"],0)
        with patch.object(editor,"now",return_value=sunday+1):
            self.assertEqual(self.quote()["remaining"],3)
            self.assertEqual(self.quote("long")["remaining"],1)
            self.call("POST","/posts",self.author,self.body(kind="long"))
            self.assertEqual(self.quote()["remaining"],3)
        with patch.object(editor,"now",return_value=sunday+2*86400):
            self.assertEqual(self.quote()["remaining"],3)
            self.assertEqual(self.quote("long")["remaining"],0)
        with patch.object(editor,"now",return_value=sunday+28*86400+1):
            self.assertEqual(self.quote()["remaining"],3)
            self.assertEqual(self.quote("long")["remaining"],1)

    def test_retries_and_deleted_reposts_cannot_inflate_allowance(self):
        first = self.call("POST","/posts",self.author,self.body())
        self.call("POST","/posts/"+first["id"]+"/repost",self.author,{"requestId":"share"})
        final = self.body(attachments=[])
        with ThreadPoolExecutor(4) as pool:
            posts = list(pool.map(lambda _:self.call("POST","/posts",self.author,final),range(4)))
        self.assertEqual(len({p["id"] for p in posts}),1)
        self.assertEqual(self.quote()["remaining"],0)
        self.call("POST","/posts",self.author,{**final,"text":"换个内容"},409)
        self.call("POST","/posts/"+first["id"]+"/repost",self.author,{"requestId":"other"},429)
        self.call("DELETE","/posts/"+first["id"],self.author)
        self.assertEqual(self.quote()["remaining"],0)
        weekly = self.call("POST","/posts",self.author,self.body(kind="long"))
        self.call("DELETE","/posts/"+weekly["id"],self.author)
        self.assertEqual(self.quote("long")["remaining"],0)

    def test_last_slot_race_and_edits_cannot_change_type(self):
        from urllib.error import HTTPError
        def compete(kind):
            req = Request(self.base+"/posts",data=json.dumps(self.body(kind=kind)).encode(),
                          headers={"Authorization":"Bearer "+self.author,"Content-Type":"application/json"})
            try:
                with urlopen(req) as result: return result.status,json.load(result)
            except HTTPError as error:
                return error.status,json.load(error)
        self.call("POST","/posts",self.author,self.body(kind="standard",text="长"*3001),400)
        self.call("POST","/posts",self.author,self.body(kind="long",text="长"*20001),400)
        for _ in range(2): self.call("POST","/posts",self.author,self.body())
        for kind,other in (("standard","long"),("long","standard")):
            with ThreadPoolExecutor(2) as pool: calls=list(pool.map(compete,[kind,kind]))
            self.assertEqual(sorted(r[0] for r in calls),[200,429])
            post=next(r[1] for r in calls if r[0]==200)
            path="/posts/"+post["id"]
            self.assertTrue(self.quote(kind,post)["allowed"])
            self.call("POST","/posts/quote",self.author,{"kind":other,"postId":post["id"]},400)
            self.call("PATCH",path,self.author,self.body_for_patch(post,kind=other),400)
            edit=self.body_for_patch(post,kind=kind,text="海边")
            changed=self.call("PATCH",path,self.author,edit)
            self.assertEqual(self.call("PATCH",path,self.author,edit),changed)
            self.call("PATCH",path,self.author,self.body_for_patch(post,kind=kind),409)
            self.assertEqual(changed["version"],2)
            self.assertEqual(self.quote(kind)["remaining"],0)

    def test_superseded_charge_fields_cannot_expand_limits(self):
        self.call("POST","/posts",self.author,self.body(confirmedCost=30),400)
        self.assertEqual(self.quote()["remaining"],3)
        self.assertEqual(self.quote("long")["remaining"],1)
        post=self.call("POST","/posts",self.author,self.body(kind="long"))
        self.assertEqual(self.quote()["remaining"],3)
        self.assertEqual(self.quote("long")["remaining"],0)
        self.call("POST","/posts/"+post["id"]+"/repost",self.author,{"requestId":"x","kind":"long"},400)

    def test_declared_image_and_movie_block_the_entire_post_even_when_private(self):
        composite = XMP.replace(b"trainedAlgorithmicMedia", b"compositeWithTrainedAlgorithmicMedia")
        jpg = photo("navy", format="JPEG", xmp=composite)
        clip = (ASSETS/"coast.mp4").read_bytes()
        marked_clip = encoded(clip + movie_box(b"uuid", provenance.XMP_UUID + XMP))
        ordinary = {"kind":"image", "dataBase64":test_service.PIXEL}
        before = self.quote()
        for visibility in ("private", "public"):
            with self.subTest(visibility=visibility):
                self.assert_prohibited("POST", "/posts", self.author,
                                       self.body(visibility=visibility, videoBase64=marked_clip))
            for kind, data in (("image", jpg), ("image", encoded(marked_png())), ("video", marked_clip)):
                with self.subTest(kind=kind, visibility=visibility, size=len(data)):
                    files = [ordinary, {"kind":kind, "dataBase64":data}, ordinary]
                    self.assert_prohibited("POST", "/posts", self.author,
                                           self.body(visibility=visibility, attachments=files), 1)
        self.assertEqual(self.quote(), before)
        self.assertEqual(self.call("GET", "/posts?mine=1", self.author)["items"], [])

    def test_quicktime_original_and_exact_download_from_historical_video(self):
        import av
        stream = io.BytesIO()
        with av.open(str(ASSETS/"coast.mp4")) as source, av.open(stream, "w", format="mov") as dest:
            track = source.streams.video[0]
            output = dest.add_stream_from_template(track, opaque=True)
            for packet in source.demux(track):
                if packet.dts is not None:
                    packet.stream = output
                    dest.mux(packet)
        clip = stream.getvalue()
        self.assertEqual(clip[8:12], b"qt  ")
        marked = clip + movie_box(b"uuid", provenance.XMP_UUID + XMP)
        self.assert_prohibited("POST", "/posts", self.author, self.body(videoBase64=encoded(marked)), 0)
        # Simulate the sanitized file and declaration retained from an older approved MOV.
        post = self.call("POST", "/posts", self.author, self.body(videoBase64=encoded(clip)))
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            review(db, "post", int(post["id"]), "approve", "已检查普通视频。", post["version"])
            db.execute("UPDATE media_labels SET label='ai_generated',inspection='iptc' WHERE post=?", (post["id"],))
        copy = self.call("GET", post["videoPath"][3:], self.viewer)
        self.assertEqual(copy, distributable(marked, "video/quicktime"))
        self.assert_prohibited("POST", "/posts", self.viewer, self.body(videoBase64=encoded(copy)), 0)

    def test_denied_publication_and_edit_leave_quota_and_versions_intact(self):
        before = self.quote()
        for _ in range(before["limit"]-1):
            original = self.call("POST", "/posts", self.author, self.body())
        path = "/posts/" + original["id"]
        denied = [{"kind":"image", "dataBase64":encoded(marked_png())}]
        valid = [{"kind":"image", "dataBase64":test_service.PIXEL}]
        edit = self.body_for_patch(original, text="#修改短动态", attachments=denied)
        extra = self.body(text="#第三篇", attachments=denied)
        self.assert_prohibited("POST", "/posts", self.author, extra, 0)
        self.assert_prohibited("POST", "/posts", self.author, self.body(kind="long", attachments=denied), 0)
        self.assert_prohibited("PATCH", path, self.author, edit, 0)
        self.assertEqual(self.call("GET", path, self.author), original)
        self.assertEqual(self.quote("long")["remaining"], 1)
        self.assertEqual(self.quote()["remaining"], 1)
        for method, route, body in (("POST", "/posts", extra), ("PATCH", path, edit)):
            corrected = {**body, "attachments":valid}
            result = self.call(method, route, self.author, corrected)
            self.assertEqual(result["moderationStatus"], "pending")
            self.assertEqual(self.call(method, route, self.author, corrected), result)
        self.assertEqual(self.quote()["remaining"], 0)

    def test_prior_declared_attachment_cannot_pass_review_or_remain_in_new_edition(self):
        files = [{"kind":"image", "dataBase64":data} for data in
                 (test_service.PIXEL, photo("gold", format="PNG"))]
        post = self.call("POST", "/posts", self.author, self.body(attachments=files))
        path = "/posts/" + post["id"]
        keep, flagged = ({"id":item["id"]} for item in post["attachments"])
        with closing(connect(self.database)) as db:
            # Simulate an older pending upload with a verified claim on its second item.
            db.execute("UPDATE post_attachments SET label='ai_generated',inspection='c2pa' WHERE id=?", (flagged["id"],))
            db.execute("BEGIN IMMEDIATE")
            changes = db.total_changes
            with self.assertRaisesRegex(ValueError, "AI"):
                review(db, "post", int(post["id"]), "approve", "已逐件核实。", post["version"],
                       [int(item["id"]) for item in (keep, flagged)])
            self.assertEqual(db.total_changes, changes)
            db.commit()
        old = self.call("GET", path, self.author)
        self.assertEqual((old["moderationStatus"], old["aiSource"]), ("pending", "c2pa"))
        self.assert_prohibited("PATCH", path, self.author, self.body_for_patch(old))
        self.assert_prohibited("PATCH", path, self.author, self.body_for_patch(old, attachments=[flagged, keep]), 0)
        self.assert_prohibited("POST", "/posts", self.viewer, self.body(imageBase64=files[1]["dataBase64"]))
        self.assertEqual(self.call("GET", path, self.author), old)
        self.call("GET", path, self.viewer, expected=404)
        fixed = self.call("PATCH", path, self.author, self.body_for_patch(old, attachments=[keep]))
        self.assertEqual([a["id"] for a in fixed["attachments"]], [keep["id"]])
        self.assertIsNone(fixed["aiLabel"])
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            review(db, "post", int(fixed["id"]), "approve", "已移除违规附件。", fixed["version"])
        self.assertEqual(self.call("GET", path, self.viewer)["version"], fixed["version"])

    def test_prior_declared_legacy_media_and_reposts_readable_but_not_republishable(self):
        original = self.call("POST", "/posts", self.author, self.body(imageBase64=photo("purple", format="PNG")))
        path = "/posts/" + original["id"]
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            review(db, "post", int(original["id"]), "approve", "普通照片。", original["version"])
        repost = self.call("POST", path + "/repost", self.viewer, {"requestId":uuid4().hex})
        copy_path = "/posts/" + repost["id"]
        with closing(connect(self.database)) as db:
            db.execute("UPDATE media_labels SET label='ai_generated',inspection='declared' WHERE post=?", (original["id"],))
        for route in (path, copy_path):
            old = self.call("GET", route, self.viewer)
            self.assertEqual((old["aiLabel"], old["aiSource"]), ("ai_generated", "recorded"))
            self.assert_prohibited("POST", route + "/repost", self.viewer, {"requestId":uuid4().hex})
        download = self.call("GET", original["imagePath"][3:], self.viewer)
        self.assertIsNone(provenance.declared_source(download, "image/png"))
        self.assert_prohibited("POST", "/posts", self.viewer,
                               self.body(attachments=[{"kind":"image", "dataBase64":encoded(download)}]), 0)
        self.assert_prohibited("PATCH", path, self.author, self.body_for_patch(original, attachments=[{"id":"legacy"}]))
        self.assert_prohibited("PATCH", copy_path, self.viewer, self.body_for_patch(repost, attachments=[]))
        for route, token in ((copy_path, self.viewer), (path, self.author)):
            hidden = self.call("PATCH", route, token, {"visibility":"private"})
            self.assert_prohibited("PATCH", route, token, {"visibility":"public"})
            self.assertEqual(self.call("GET", route, token), hidden)
        self.call("DELETE", path, self.author)
        self.call("GET", path, self.author, expected=404)

    def test_historical_unverified_guess_and_assisted_caption_do_not_prevent_publication(self):
        import_data = photo("green", format="PNG")
        original = self.call("POST", "/posts", self.author,
                             self.body(text="AI 校对，已翻译的文字", imageBase64=import_data))
        with closing(connect(self.database)) as db, db:
            db.execute("BEGIN IMMEDIATE")
            db.execute("UPDATE media_labels SET label='likely_ai',inspection='vision_v1' WHERE post=?", (original["id"],))
            review(db, "post", int(original["id"]), "approve", "人工核实为普通照片。", original["version"])
        path = "/posts/" + original["id"]
        repost = self.call("POST", path + "/repost", self.viewer, {"requestId":uuid4().hex})
        self.assertIsNone(repost["aiLabel"])
        voice = (ASSETS/"tone.m4a").read_bytes()
        comment = self.call("POST", path + "/comments", self.viewer,
                            {"requestId":uuid4().hex,"text":"语音转写文字","audioBase64":encoded(voice)})
        self.assertGreater(comment["audioDuration"], 0)
        self.assertEqual(comment["text"], "语音转写文字")
        again = self.call("POST", "/posts", self.viewer, self.body(imageBase64=import_data))
        self.assertIsNone(again["aiLabel"])

    def test_article_requires_a_real_cover_header_and_valid_inline_slots(self):
        cover = {"kind":"image","dataBase64":test_service.PIXEL}
        video = {"kind":"video","dataBase64":encoded((ASSETS/"coast.mp4").read_bytes())}
        for invalid in [{"articleTitle":""},{"articleTitle":"ok\nno"},{"articleTitle":"a"*81},
                        {"articleLead":"   "},{"articleLead":"a"*241},{"text":"\n"},
                        {"attachments":[]},{"attachments":[video,cover]},
                        {"mediaParagraphs":[1]},{"mediaParagraphs":[-1,1]},
                        {"mediaParagraphs":[0,3]},{"mediaParagraphs":[0,True]}]:
            body = self.body(kind="long",text="一\n二",attachments=[cover,cover,cover],mediaParagraphs=[0,2])
            self.call("POST","/posts",self.author,{**body,**invalid},400)
        self.call("POST","/posts",self.author,self.body(articleTitle="仅长文"),400)
        self.assertEqual(self.quote("long")["remaining"],1)
        article = self.call("POST","/posts",self.author,
              self.body(kind="long",articleTitle="Coast 36",articleLead="Clouds 35",text="一\n二",
                        attachments=[cover,video,cover],mediaParagraphs=[0,2],layout="horizontal",placement="before"))
        self.assertEqual((article["layout"],article["placement"]), ("stack","after"))
        self.assertEqual([a["kind"] for a in article["attachments"]],["image","video","image"])
        self.assertEqual(article["mediaParagraphs"],[0,2])
        path = "/posts/"+article["id"]
        self.call("GET",path,self.viewer,expected=404)
        self.assertNotIn(article["id"],[r["postId"] for r in self.call("GET","/trends",self.viewer)["longPosts"]])
        ids = [int(a["id"]) for a in article["attachments"]]
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            review(db,"post",int(article["id"]),"approve","已核对长文和全部附件。",article["version"],ids)
            db.commit()
        fresh = self.call("GET",path+"/detail",self.viewer)["post"]
        self.assertEqual((fresh["articleTitle"],fresh["articleLead"],fresh["mediaParagraphs"]), ("Coast 36","Clouds 35",[0,2]))
        for q in ("coast","clouds"):
            self.assertIn(article["id"],[p["id"] for p in self.call("GET","/posts?q="+q,self.viewer)["items"]])
        repost = self.call("POST",path+"/repost",self.viewer,{"requestId":uuid4().hex})
        self.assertEqual((repost["articleTitle"],repost["mediaParagraphs"]),("Coast 36",[0,2]))
        board = self.call("GET","/trends",self.viewer)["longPosts"]
        row, = [item for item in board if item["postId"]==article["id"]]
        self.assertEqual(row["title"],article["articleTitle"])
        self.assertEqual(row["coverPath"],fresh["attachments"][0]["thumbnailPath"] or fresh["attachments"][0]["path"])
        self.call("GET",row["coverPath"][3:],self.viewer)
        refs = [{"id":str(i)} for i in ids]
        self.call("PATCH",path,self.author,self.body_for_patch(article,attachments=refs[1:]),400)
        changed = self.call("PATCH",path,self.author,self.body_for_patch(
            article,articleTitle="新标题",mediaParagraphs=[1],attachments=[refs[2],refs[1]]))
        self.assertEqual(changed["articleLead"],"Clouds 35")
        self.assertEqual(changed["mediaParagraphs"],[1])
        self.assertEqual(changed["attachments"][0]["id"],str(ids[2]))
        self.assertNotIn(article["id"],[r["postId"] for r in self.call("GET","/trends",self.viewer)["longPosts"]])
        self.call("GET",row["coverPath"][3:],self.viewer,expected=404)

    def test_all_grid_sizes_and_horizontal_preserve_nine_slots(self):
        image = {"kind":"image","dataBase64":test_service.PIXEL}
        post = self.call("POST","/posts",self.author,self.body(attachments=[image]*9,layout="grid9"))
        path="/posts/"+post["id"]
        self.assertEqual((post["layout"],len(post["attachments"])),("grid9",9))
        for layout in ["grid6","grid4","horizontal"]:
            refs=[{"id":a["id"]} for a in reversed(post["attachments"])]
            post=self.call("PATCH",path,self.author,self.body_for_patch(post,layout=layout,attachments=refs))
            self.assertEqual(post["layout"],layout)
            self.assertEqual([a["id"] for a in post["attachments"]],[a["id"] for a in refs])
        self.call("POST","/posts",self.author,self.body(layout="grid5"),400)
        self.assertEqual(self.quote()["remaining"],2)

    def test_ordered_mixed_media_and_moderation(self):
        movie=(ASSETS/"coast.mp4").read_bytes()
        raw_image=marked_png(XMP.replace(b"trainedAlgorithmicMedia", b"digitalCapture"))
        files=[{"kind":"image","dataBase64":base64.b64encode(raw_image).decode()},
               {"kind":"video","dataBase64":base64.b64encode(movie).decode()}]
        first=self.call("POST","/posts",self.author,self.body(attachments=files,layout="stack",placement="before"))
        key=first["id"]
        path="/posts/"+key
        self.assertEqual(first["moderationStatus"],"pending")
        self.assertIsNone(first["aiLabel"])
        a,b=first["attachments"]
        self.assertEqual((a["width"],a["height"],a["kind"],b["kind"]),(1,1,"image","video"))
        self.assertTrue(b["duration"]>0 and b["thumbnailPath"] and b["width"])
        self.assertEqual(self.call("GET",a["path"][3:],self.author),distributable(raw_image,"image/png"))
        self.call("GET",b["path"][3:],self.viewer,expected=404)
        cli=[sys.executable,str(Path(__file__).with_name("moderate.py")),"--db",str(self.database)]
        folder=Path(self.directory.name)
        ids=[int(a["id"]),int(b["id"])]
        for i,asset in enumerate((a,b)):
            destination=folder/(uuid4().hex+".sample")
            subprocess.run(cli+["inspect","post",key,"--attachment",asset["id"],"--media",str(destination)],capture_output=True,check=True)
            self.assertEqual(destination.read_bytes(),self.call("GET",asset["path"][3:],self.author))
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            with self.assertRaises(ValueError): review(db,"post",int(key),"approve","仅核对第一件。",1,ids[:1])
            review(db,"post",int(key),"approve","已逐件复核。",1,ids)
            db.commit()
        self.assertEqual(self.call("GET",path,self.viewer)["attachments"],first["attachments"])
        req=Request(self.base+b["path"][3:],headers={"Authorization":"Bearer "+self.viewer,"Range":"bytes=2-9"})
        with urlopen(req) as response: self.assertEqual((response.status,len(response.read())),(206,8))
        rep=self.call("POST",path+"/repost",self.viewer,{"requestId":"share"})
        self.assertNotEqual(rep["attachments"][0]["path"],a["path"])
        row=self.call("PATCH",path,self.author,self.body_for_patch(first,layout="grid",placement="after",attachments=[{"id":b["id"]},{"id":a["id"]}]))
        self.assertEqual([n["id"] for n in row["attachments"]],[b["id"],a["id"]])
        self.assertEqual((row["layout"],row["placement"],row["moderationStatus"]),("grid","after","pending"))
        self.call("GET",rep["attachments"][1]["path"][3:],self.viewer,expected=404)
        with closing(connect(self.database)) as db:
            with self.assertRaises(ValueError): review(db,"post",int(key),"approve","过期版本。",1,ids)
        update=self.body_for_patch(row,attachments=[{"id":a["id"]}])
        reduced=self.call("PATCH",path,self.author,update)
        self.assertEqual(len(reduced["attachments"]),1)
        self.call("GET",b["path"][3:],self.author,expected=404)
        self.call("GET",b["thumbnailPath"][3:],self.author,expected=404)
        other=self.call("POST","/posts",self.author,self.body())
        self.call("PATCH","/posts/"+other["id"],self.author,self.body_for_patch(other,attachments=[{"id":a["id"]}]),400)
        self.call("PATCH",path,self.author,self.body_for_patch(reduced,attachments=[{"id":a["id"]}]*2),400)
        self.call("POST","/posts",self.author,self.body(attachments=[files[0]]*10),400)
        self.assertEqual(self.call("GET",path,self.author)["version"],reduced["version"])

    def test_legacy_and_repost_commentary_and_reporting(self):
        original=self.call("POST","/posts",self.author,self.body(imageBase64=test_service.PIXEL,text="原文 #风景"))
        path="/posts/"+original["id"]
        self.assertEqual(original["attachments"][0]["id"],"legacy")
        updated=self.call("PATCH",path,self.author,self.body_for_patch(original,text="新版 #散步",attachments=[{"id":"legacy"}]))
        self.call("GET",original["imagePath"][3:],self.author,expected=404)
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            review(db,"post",int(original["id"]),"approve","已核对图片和正文。",updated["version"])
            db.commit()
        rep=self.call("POST",path+"/repost",self.viewer,{"requestId":"repost"})
        rp="/posts/"+rep["id"]
        note=self.call("PATCH",rp,self.viewer,self.body_for_patch(rep,text="走过这里",attachments=[]))
        self.assertEqual((note["text"],note["commentary"]),(updated["text"],"走过这里"))
        self.assertEqual(len(note["attachments"]),1)
        self.assertEqual(self.call("GET","/posts?q=%E8%B5%B0%E8%BF%87",self.author)["items"][0]["id"],rep["id"])
        report=self.call("POST","/reports",self.author,{"postId":rep["id"],"reason":"需要复核附言"})["id"]
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            resolve_report(db,int(report),"remove","违规附言被移除。")
            db.commit()
        self.call("GET",rp,self.author,expected=404)
        self.assertEqual(self.call("GET",path,self.author)["text"],"新版 #散步")

    def test_expired_report_does_not_delete_later_edition(self):
        post=self.call("POST","/posts",self.author,self.body())
        path="/posts/"+post["id"]
        report=self.call("POST","/reports",self.viewer,{"postId":post["id"],"reason":"复核内容"})["id"]
        self.call("PATCH",path,self.author,self.body_for_patch(post,text="编辑后的正文"))
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            with self.assertRaises(ValueError): resolve_report(db,int(report),"remove","核对原版")
            db.rollback()
        self.assertEqual(self.call("GET",path,self.viewer)["text"],"编辑后的正文")

    def test_repost_counts_once_towards_topic_heat_and_short_quota(self):
        post=self.call("POST","/posts",self.author,self.body(text="#云霞",kind="long"))
        with closing(connect(self.database)) as db:
            db.execute("BEGIN IMMEDIATE")
            review(db,"post",int(post["id"]),"approve","已核对封面。",post["version"])
            db.commit()
        self.call("POST","/posts/"+post["id"]+"/repost",self.viewer,{"text":"#云霞 #夜读","requestId":"tagged-share"})
        hot={entry["topic"]:entry["postCount"] for entry in self.call("GET","/trends",self.author)["items"]}
        self.assertEqual((hot["云霞"],hot["夜读"]),(2,1))
        self.assertEqual(self.call("POST","/posts/quote",self.viewer,{"kind":"standard"})["remaining"],2)
        self.assertEqual(self.call("POST","/posts/quote",self.viewer,{"kind":"long"})["remaining"],1)
