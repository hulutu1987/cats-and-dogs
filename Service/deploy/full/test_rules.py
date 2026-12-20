"""Run locally with FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9000 python3 test_rules.py.

Each run has its own disposable demo namespace. This test does not accept a public host.
"""
import base64
import json
import os
import re
import time
import unittest
import urllib.error
import urllib.request
import uuid

from rules import inherit_invites, rules


class Invitations(unittest.TestCase):
    def test_offline_invite_inheritance_fails_closed(self):
        document = rules(["uid=alpha","email=beta@example.com"])
        self.assertEqual(inherit_invites(document),document)
        document["rules"]["live"]["media"]["$id"][".read"] = False
        with self.assertRaises(ValueError):
            inherit_invites(document)
        for value in ("auth != null", "auth != null && (auth.uid === 'a' || true)", True):
            document["rules"]["live"]["events"][".read"] = value
            with self.assertRaises(ValueError):
                inherit_invites(document)

    def test_deny_without_valid_invites(self):
        for invites in ([], ["uid="], ["email="], ["uid=' || true || '"], ["email=foo@localhost"]):
            with self.assertRaises(ValueError):
                rules(invites)

    def test_avatar_upgrade_is_only_one_new_profile_field(self):
        expected = rules(["uid=alpha", "email=beta@example.com"])
        previous = json.loads(json.dumps(expected))
        del previous["rules"]["live"]["events"]["$id"]["avatar"]
        self.assertEqual(inherit_invites(previous), expected)
        previous["rules"]["live"]["events"]["$id"]["bio"][".validate"] = False
        with self.assertRaises(ValueError):
            inherit_invites(previous)


host = os.environ.get("FIREBASE_DATABASE_EMULATOR_HOST", "")


@unittest.skipUnless(re.fullmatch(r"127\.0\.0\.1:[0-9]{1,5}", host), "Local RTDB Emulator required")
class RoomRules(unittest.TestCase):
    def request(self, path, who=None, value=..., allowed=True, *, method=None, silent=False, override=None):
        url = f"http://{host}/{path}.json?ns={self.ns}"
        if silent:
            url += "&print=silent"
        headers = {"Content-Type": "application/json"}
        if override is not None:
            headers["X-HTTP-Method-Override"] = override
        if who == "fixture":
            headers["Authorization"] = "Bearer owner"  # local emulator
        elif who:
            def encode(obj):
                return base64.urlsafe_b64encode(json.dumps(obj).encode()).decode().rstrip("=")
            now = int(time.time())
            mock = {"iss": "https://securetoken.google.com/" + self.ns, "aud": self.ns,
                    "iat": now, "exp": now + 3600, "auth_time": now, "sub": who, "user_id": who,
                    "email": who + "@example.com", "firebase": {"sign_in_provider": "password"}}
            url += "&auth=" + encode({"alg": "none", "typ": "JWT"}) + "." + encode(mock) + "."
        req = urllib.request.Request(url, method=method or ("GET" if value is ... else "PUT"), headers=headers,
                                     data=None if value is ... else json.dumps(value).encode())
        data = None
        try:
            with urllib.request.urlopen(req, timeout=8) as response:
                code = response.status
                data = response.read()
        except urllib.error.HTTPError as error:
            code = error.code
            error.close()
        self.assertIn(code, ((204,) if silent else (200,)) if allowed else (401, 403), (path, who, allowed))
        return json.loads(data) if data else None

    def setUp(self):
        self.ns = "demo-cats-" + uuid.uuid4().hex[:12]
        self.request(".settings/rules", "fixture", rules(["uid=alpha", "email=beta@example.com"]))

    def test_explicit_unlisted_share(self):
        post, profile, token = "1012345678901234", "1012345678901233", "1b"*16
        self.event(profile,"profile",name="alice")
        self.event(post,"post",text="原创文字")
        stamp = self.request("live/events/"+post, "alpha")["created"]
        share = dict(source=post,post=post,edition=post,name="alice",created=stamp,text="原创文字")
        path = "live/shared/"+token
        for resource in ["live", "live/events", "live/events/"+post, "live/media/"+post, "live/shared", path]:
            self.request(resource, allowed=False)
        self.request(path,None,share,False)
        self.request(path,"not-invited",share,False)
        for patch in [dict(name="other"),dict(text="not the same"),dict(uid="alpha"),dict(note="leak"),
                      dict(cover="video-original"),dict(cover="/9j/AA=="),dict(locationCity="location"),dict(edition=profile)]:
            self.request(path, "alpha", {**share,**patch}, False)
        self.request(path,"beta",share)
        self.assertEqual(self.request(path),share)
        self.request(path,"alpha",share,False)
        self.request("live/shared",allowed=False)
        self.request("live/events/"+post,allowed=False)
        self.event("1012345678901235","block",target="beta",value=1)
        self.request("live/shared/"+"ab"*16,"beta",share,False)

    def test_public_share_edited_repost_and_cover(self):
        post = "1022345678901234"
        self.event("1022345678901232","profile",name="alice")
        self.event("1022345678901233","profile",who="beta",name="bobby")
        self.request("approved/image", "fixture", "aW1hZ2U=")
        self.request("live", "alpha", self.pair(post, "aW1hZ2U=", text="original"), method="PATCH")
        self.event("1022345678901235", "edit", target=post, text="updated", version=1)
        self.event("1022345678901236", "repost", who="beta", target=post, text="read this")
        stamp = self.request("live/events/"+post, "alpha")["created"]
        shared = dict(post="1022345678901236",source=post,edition="1022345678901235",created=stamp,
                      name="alice",by="bobby",text="updated",note="read this",cover="/9j/AA==")
        path = "live/shared/" + "c1"*16
        for patch in [dict(by="alice"),dict(text="original"),dict(note="different"),dict(name="bobby"),
                      dict(cover="AAAAIGZ0eXBtcDQy"),dict(cover="/9j/"+"a"*174764)]:
            self.request(path, "beta", {**shared,**patch}, False)
        self.request(path,"alpha",shared)
        self.assertEqual(self.request(path),shared)

    def indexed(self, key, op, user="alpha", **fields):
        event = {"uid": user, "created": {".sv": "timestamp"}, "op": op, **fields}
        owner = event["uid"]
        payload = {"events/" + key: event}
        if op in ("post", "repost"):
            kind = event.setdefault("kind", "standard")
            active = self.request("live/limits/" + owner, "fixture") or {}
            slot = event.setdefault("slot", "w" if kind == "long" else
                                   next((v for v in ("s1", "s2", "s3") if v not in active), "s3"))
            payload["limits/" + owner + "/" + slot] = key
            if event.get("requestId"):
                payload["receipts/" + owner + "/" + op + "/" + event["requestId"]] = key
        if op == "profile":
            payload["names/" + fields["name"].lower()] = owner
            payload["handles/" + owner] = key
        if op == "block":
            payload["blocks/" + owner + "/" + fields["target"]] = key
        return payload

    def event(self, key, op, allowed=True, who="alpha", **fields):
        self.request("live", who, self.indexed(key, op, who, **fields), allowed, method="PATCH")

    def pair(self, key, media, **fields):
        args = {"op": "post", "blob": "image", **fields}
        return {**self.indexed(key, **args), "media/" + key: media}

    def denied_patch(self, updates, who="alpha"):
        # Inspect the whole room as the emulator fixture. Ordinary readers cannot
        # see unreleased media, so a permission denial alone cannot prove rollback.
        before = self.request("live", "fixture")
        self.request("live", who, updates, False, method="PATCH")
        self.assertEqual(before, self.request("live", "fixture"))

    def test_avatar_permissions_and_boundaries(self):
        first, second, third = ("107234567890123" + n for n in ("0", "1", "2"))
        self.event(first, "profile", name="alice", avatar="cat_10")
        self.event(second, "profile", name="alice", avatar="dog_01")
        self.request("live/events/"+first, allowed=False)
        self.request("live/events/"+first, "stranger", allowed=False)
        self.request("live/events/"+first+"/avatar", "beta", "dog_02", False)
        for value in ["cat_0", "cat_00", "dog_11", "cat_1", "https://example.org",
                      "jpeg:/9j/AAAA", "jpeg:/9j/"+"A"*65532+"/9k=", {"field": "dog_02"}, 1]:
            self.denied_patch(self.indexed(third, "profile", name="alice", avatar=value))
        self.denied_patch(self.indexed(third, "post", text="post", avatar="dog_01"))
        self.denied_patch(self.indexed(third, "profile", name="alice", avatar="cat_01"), "beta")
        self.event(third, "profile", name="alice", avatar="")

    def test_atomic_image_and_voice(self):
        post, reply = "1000000000000001", "1000000000000002"
        image = "aW1hZ2U="
        audio = "AAAAIGZ0eXBNNEEgAAAA"
        self.request("approved/image", "fixture", image)
        receipt = self.request("live", "alpha", self.pair(post, image, text="photo"), method="PATCH")
        event = self.request("live/events/" + post, "beta")
        self.assertIsInstance(event["created"], int)
        self.assertEqual(receipt["events"][post], event)
        self.assertEqual(self.request("live/media/" + post, "beta"), image)
        self.request("live", "beta", self.pair(reply, audio, uid="beta", op="comment", target=post,
                                                text="voice", blob="audio"), method="PATCH", silent=True)
        self.assertEqual(self.request("live/media/" + reply, "alpha"), audio)
        self.assertEqual(self.request("live/events/" + reply, "alpha")["target"], post)
        self.request("live", "alpha", allowed=False)
        self.request("live/media", "beta", allowed=False)
        self.request("live/media/" + reply, "other", allowed=False)
        self.request("live/media/" + post, allowed=False)
        self.denied_patch(self.pair(post, image))
        self.denied_patch({"events/" + post: None, "media/" + post: None})

    def test_atomic_rejections_rollback_both_paths(self):
        post, key, other = "1000000000000001", "1000000000000002", "1000000000000003"
        image = "aW1hZ2U="
        audio = "AAAAIGZ0eXBNNEEgAAAA"
        self.event(post, "post", text="original")
        self.denied_patch(self.pair(key, image))  # No approved image yet.
        self.request("approved/image", "fixture", image)
        self.denied_patch(self.pair(key, image), None)
        self.denied_patch(self.pair(key, image, uid="other"), "other")
        for label, updates in {
            "forged author": self.pair(key, image, uid="beta"),
            "forged clock": self.pair(key, image, created=1),
            "unapproved": self.pair(key, "ZmFrZQ=="),
            "unknown field": self.pair(key, image, extra=1),
            "no blob reference": self.pair(key, image, text="ordinary", blob=None),
            "image as voice": self.pair(key, image, op="comment", target=post, blob="audio"),
            "voice as image": self.pair(key, audio),
            "voice on post": self.pair(key, audio, blob="audio"),
            "missing post": self.pair(key, audio, op="comment", target=other, blob="audio"),
            "invalid audio": self.pair(key, "YXVkaW8=", op="comment", target=post, blob="audio"),
            "oversized": self.pair(key, audio + "A"*699036, op="comment", target=post, blob="audio"),
            "wrong ID": self.pair("0000000000000000", image),
            "missing attachment": {"events/" + key: self.pair(key, image)["events/" + key]},
            "mismatched IDs": {"events/" + key: self.pair(key, image)["events/" + key], "media/" + other: image},
            "extra path": {**self.pair(key, image), "private/" + key: 1},
            "unauthorized edit": {**self.pair(key, image), "events/" + post + "/text": "replaced"},
        }.items():
            with self.subTest(label=label):
                self.denied_patch(updates)
        self.assertIsNone(self.request("live/media", "fixture"))
        self.assertIsNone(self.request("live/events/" + key, "fixture"))

    def test_android_patch_override_preserves_source_for_reference(self):
        original, ref = "1000000000000001", "1000000000000002"
        image = "aW1hZ2U="
        self.request("approved/image", "fixture", image)
        self.request("live", "alpha", self.pair(original, image), method="POST", override="PATCH", silent=True)
        self.event(ref, "post", imageRef=original, who="beta")
        self.assertEqual(self.request("live/media/" + original, "beta"), image)
        self.assertEqual(self.request("live/events/" + ref, "alpha")["imageRef"], original)

    def test_reuse_existing_approved_image_without_media_copy(self):
        first, second, third, old = [str(10**15+i) for i in range(4)]
        image = "aW1hZ2U="
        self.request("approved/image", "fixture", image)
        self.request("live", "alpha", self.pair(first, image), method="PATCH")
        self.event(second, "post", who="beta", imageRef=first, requestId="reference")
        self.event(third, "post", text="Same image", imageRef=first)
        self.assertEqual(self.request("live/events/" + second, "alpha")["imageRef"], first)
        self.assertEqual(self.request("live/media/" + first, "beta"), image)
        self.assertEqual(self.request("live/media", "fixture"), {first: image})
        self.request("live/media/" + second, "alpha", allowed=False)
        self.request("live/media/" + second, "beta", image, False)
        self.request("live/media/" + first, "other", allowed=False)
        self.request("approved/image", "beta", allowed=False)
        # The same check applies to an original published via the two legacy PUTs.
        self.request("live/media/" + old, "alpha", image)
        self.event(old, "post", blob="image")
        self.event("1000000000000101", "post", text="", who="beta", imageRef=old)

    def test_reference_must_be_direct_and_previously_approved(self):
        post, audio, ref, ordinary, pending, key = [str(10**15+i) for i in range(6)]
        image = "aW1hZ2U="
        self.request("approved/image", "fixture", image)
        self.request("live", "alpha", self.pair(post, image), method="PATCH")
        self.request("live", "alpha", self.pair(audio, "AAAAIGZ0eXBNNEEgAAAA", op="comment",
                                                target=post, blob="audio"), method="PATCH")
        self.event(ref, "post", imageRef=post)
        self.event(ordinary, "post", who="beta", text="no attachment")
        self.request("live/media/" + pending, "beta", image)
        for value in (key, ref, audio, ordinary, pending, "1000000000000999", "0123456789012345",
                      "1", post + "1", post + "/uid", int(post), False, {"id": post}):
            with self.subTest(imageRef=value):
                self.event(key, "post", False, text="otherwise valid", imageRef=value)
        self.event(key, "post", False, who="other", imageRef=post)
        self.event(key, "post", False, uid="beta", imageRef=post)
        self.event(key, "comment", False, target=post, text="comment", imageRef=post)
        self.event(key, "repost", False, target=post, imageRef=post)
        self.event(key, "edit", False, target=post, text="edit", version=1, imageRef=post)
        self.event(pending, "post", False, imageRef=post)  # Earlier staged media under this new ID.
        self.event(pending, "post", False, imageRef=post, blob="image")
        self.request("approved/image", "fixture", "bmV3")
        self.event(key, "post", False, imageRef=post)
        self.request("approved/image", "fixture", None)
        self.event(key, "post", False, imageRef=post)
        self.assertIsNone(self.request("live/events/" + key, "fixture"))

    def test_reference_batch_cannot_invent_original_or_attach_second_blob(self):
        post, key, created = [str(10**15+i) for i in range(3)]
        image = "aW1hZ2U="
        self.request("approved/image", "fixture", image)
        self.request("live", "alpha", self.pair(post, image), method="PATCH")
        def reference(source):
            return self.indexed(key, "post", imageRef=source)
        self.denied_patch({**self.pair(created, image), **reference(created)})
        self.denied_patch({**reference(post), "media/" + key: image})
        self.denied_patch(self.pair(key, image, imageRef=post))
        self.denied_patch(self.pair(key, image, imageRef=key))
        self.denied_patch({**reference(post), "media/" + post: image})
        self.request("live", "alpha", reference(post), method="PATCH", silent=True)
        self.assertEqual(self.request("live/media", "fixture"), {post: image})

    def test_immutable_store_and_scoped_invitations(self):
        self.request("live/events", "alpha")
        self.request("live/events", "beta")
        self.request("live/events", "other", allowed=False)
        self.request("live/events", allowed=False)
        self.request("live", "alpha", allowed=False)
        self.request("approved/image", "alpha", allowed=False)
        key = "1000000000000001"
        for fields in ({"unknown": True}, {"uid": "beta"}, {"created": 1}, {"name": " "},
                       {"requestId": "🧪"}, {"value": 1}, {"requestId": "x"*81}):
            self.event(key, "profile", False, **dict({"name": "A"}, **fields))
        self.event("0000000000000000", "profile", False, name="A")
        self.event(key, "profile", False, who="other", name="X")
        self.event(key, "profile", name="A", bio="")
        self.event(key, "profile", False, name="overwrite")
        self.request("live/events/" + key, "alpha", None, False)

    def test_activity_and_cross_account_access(self):
        post, reply, other, key = [str(10**15+i) for i in range(4)]
        self.event(post, "post", text="#Cats", layout="stack", placement="after",
                   deviceModel="Pixel", locationCity="Berlin", requestId="test-1")
        self.event(reply, "comment", who="beta", text="ok", target=post)
        self.event(other, "post", text="different")
        self.event(key, "comment", False, target=other, parentId=reply, text="wrong thread")
        self.event(key, "comment", False, target=reply, text="not a post")
        self.event(key, "comment", False, target=post, text="x"*1001)
        self.event(key, "vote", False, target=key, value=1)
        self.event(key, "vote", False, target=reply, value=2)
        self.event(key, "follow", False, target="beta", value=-1)
        self.event(key, "follow", False, target="alpha", value=1)
        self.event(key, "edit", False, who="beta", target=post, text="bad", version=1)
        self.event(key, "edit", False, target=post, text="bad", version=1.5)
        self.event(key, "read", False, who="beta", target=reply)
        self.event(key, "read", target=reply)
        self.event("1000000000000004", "vote", target=reply, value=-1)
        self.event("1000000000000005", "comment", target=post, parentId=reply, text="reply")
        self.event("1000000000000006", "follow", target="beta", value=1)
        self.event("1000000000000007", "view", who="beta", target=post)
        self.event("1000000000000008", "repost", target=post)
        self.event("1000000000000009", "edit", target=post, text="updated", version=1)

    def test_media_must_match_the_event_and_be_released_before_reads(self):
        key, other = "1000000000000100", "1000000000000200"
        image = "aW1hZ2U="
        self.request("approved/image", "fixture", image)
        self.request("approved/image", "alpha", image, False)
        self.event(key, "post", False, blob="image")
        path = "live/media/" + key
        self.request(path, "alpha", "ZmFrZQ==", False)
        self.request(path, "alpha", image)
        self.request(path, "beta", allowed=False)
        self.request(path, "alpha", image, False)
        self.event(key, "post", blob="image", text="")
        self.request(path, "beta")
        self.request(path, "other", allowed=False)
        audio = "AAAAIGZ0eXBNNEEg" + "A"*(699052-16)
        self.request("live/media/" + other, "alpha", audio + "AAAA", False)
        self.request("live/media/" + other, "alpha", audio)
        self.event(other, "post", False, blob="image")
        self.event(other, "comment", target=key, blob="audio")
        self.request("live/media/" + other, "beta")


    def article(self, key, **fields):
        cover = "Y292ZXI="
        self.request("approved/image","fixture",cover)
        defaults = dict(kind="long", layout="stack", placement="after", articleTitle="标题", articleLead="前文",
                        text="正文", m0="image")
        update = self.indexed(key,"post",**{**defaults, **fields})
        update["gallery/"+key+"/0"] = cover
        return update

    def test_gallery_structure_approvals_and_atomicity(self):
        key,other,edit,short = [str(10**15+i) for i in range(4)]
        video = "dmlkZW8="
        self.request("approved/video","fixture",video)
        post = self.article(key,m1="video",p1=1)
        photo_path,video_path = "gallery/"+key+"/0","gallery/"+key+"/1"
        post[video_path] = video
        event = "events/"+key
        for values in ({"articleTitle":" "},{"articleLead":"\n "},{"text":""},{"articleTitle":"题"*81},
                       {"articleLead":"摘"*241},{"articleTitle":None},{"articleLead":None},{"p1":-1},
                       {"p1":None},{"p1":1.5},{"p2":1},{"layout":"grid9"},{"placement":"before"},
                       {"m1":"image"},{"m0":"keep0"},{"m9":"image"},{"m4":"image","p4":1}):
            self.denied_patch({**post,event:{**post[event],**values}})
        self.denied_patch({**post,photo_path:"ZmFrZQ=="})
        self.denied_patch({**post,video_path:"ZmFrZQ=="})
        self.denied_patch({k:v for k,v in post.items() if k!=photo_path})
        self.denied_patch({**post,"gallery/"+key+"/2":video})
        self.denied_patch({**post,"gallery/"+other+"/1":video})
        self.denied_patch({photo_path:post[photo_path]})
        self.request("live","alpha",post,method="PATCH")
        self.assertEqual(self.request("live/"+video_path,"beta"),video)
        self.request("live/"+video_path,"other",allowed=False)
        self.request("live/gallery/"+key,"alpha",allowed=False)
        self.denied_patch({photo_path:None})
        self.denied_patch({video_path:video})
        self.event(edit,"edit",target=key,version=1,articleTitle="更新",articleLead="前文",text="正文",
                   layout="stack",placement="after",m0="keep0",m1="keep1",p1=0)
        self.event(other,"edit",False,target=key,version=2,text="隐藏封面")
        self.event(other,"post",False,text="短篇",articleTitle="无效")
        self.event(other,"post",False,text="短篇",m1="image")
        self.event(other,"post",False,text="短篇",m0="keep0")
        self.event(short,"post",layout="horizontal",text="横向")
        self.event(other,"edit",False,target=short,version=1,text="伪长文",articleLead="前文")

    def test_quota_server_clock_and_replays(self):
        ids = [str(10**15+i) for i in range(16)]
        self.event(ids[0], "post", text="one", slot="s1", requestId="A")
        self.event(ids[1], "post", False, text="again", slot="s2", requestId="A")
        self.event(ids[1], "post", text="two", slot="s2", requestId="B")
        self.event(ids[2], "repost", target=ids[1], slot="s3", requestId="C")
        for slot in ("s1", "s2", "s3", "s4", "w"):
            self.event(ids[3], "post", False, text="extra", slot=slot)
        self.request("live","alpha",self.article(ids[4],text="长"*20000),method="PATCH")
        self.event(ids[5], "post", False, text="again", kind="long")
        self.event(ids[5], "post", False, text="again", kind="long", slot="s1")
        self.event(ids[5], "edit", text="长"*20000, version=1, target=ids[4], articleTitle="标题", articleLead="前文", m0="keep0", layout="stack", placement="after")
        self.event(ids[6], "edit", False, text="长"*3001, version=1, target=ids[0])
        self.event(ids[6], "edit", False, kind="long", text="change", version=1, target=ids[0])
        self.event(ids[6], "post", text="separate user", who="beta")
        self.event(ids[7], "post", False, text="x"*3001, who="beta")
        self.event(ids[8], "post", False, text="x"*20001, kind="long", who="beta")
        bypass = self.indexed(ids[9], "post", text="bypass", slot="s1")
        del bypass["limits/alpha/s1"]
        self.denied_patch(bypass)
        self.denied_patch({"limits/alpha/s1": None})
        self.denied_patch({"limits/alpha/s2": ids[6]})
        self.denied_patch({"limits/alpha/w": ids[3]})
        self.denied_patch({"receipts/alpha/post/A": None})
        self.event(ids[9], "post", False, text="too soon", slot="s1", created=0)
        # Fixture old slots at the precise preceding period's last millisecond.
        now = int(time.time()*1000)
        day = 86400000
        monday = now - (now+3*day)%(7*day)
        for slot, stamp, key, kind in (("s2", now-now%day-1, ids[10], "standard"),
                                      ("w", monday-1, ids[11], "long")):
            prior = self.request("live/limits/alpha/"+slot, "fixture")
            self.request("live/events/"+prior+"/created","fixture",stamp)
            if kind=="long":
                self.request("live","alpha",self.article(key,slot=slot),method="PATCH")
            else:
                self.event(key, "post", slot=slot, kind=kind, text="next period")
            self.event(ids[12], "post", False, slot=slot, kind=kind, text="not cumulative")

    def test_profile_claims_and_reassignment(self):
        a,b,c,d,e = [str(10**15+i) for i in range(5)]
        self.event(a, "profile", name="小猫 Alex", city="Berlin", website="https://example.org/me?lang=en")
        self.event(b, "profile", False, who="beta", name="小猫 ALEX")
        self.event(b, "profile", False, name="changed")  # Must release old name in same commit.
        self.denied_patch({"names/小猫 alex":None})
        self.denied_patch({"names/小猫 alex":"beta"},"beta")
        self.denied_patch({"handles/alpha":None})
        self.event(b, "profile", name="小猫 ALEX", city="", website="")
        for key, value in [("city","x"*61),("website","http://example.org"),("website","javascript:alert(1)"),
                           ("bio","x"*301),("name","A  B"),("name"," name"),("name","x"*41)]:
            fields = {"name":"小猫 Alex", key:value}
            patch = self.indexed(c, "profile", **fields)
            if key=="name": patch["names/小猫 alex"]=None
            self.denied_patch(patch)
        change = self.indexed(c, "profile", name="Milo", bio="猫和狗")
        change["names/小猫 alex"] = None
        self.request("live", "alpha", change, method="PATCH")
        self.event(d, "profile", who="beta", name="小猫 Alex")
        self.event(e, "profile", False, who="beta", name="Milo")
        self.assertEqual(self.request("live/names", "fixture"), {"milo":"alpha","小猫 alex":"beta"})

    def test_blacklist_enforcement(self):
        keys=[str(10**15+i) for i in range(12)]
        self.event(keys[0], "post", text="a")
        self.event(keys[1], "post", text="b", who="beta")
        self.event(keys[2], "block", False, target="alpha", value=1)
        self.event(keys[2], "block", target="beta", value=1)
        self.denied_patch({"blocks/alpha/beta":None})
        self.denied_patch({"blocks/alpha/beta":keys[0]},"beta")
        for who, peer, post in (("alpha","beta",keys[1]),("beta","alpha",keys[0])):
            self.event(keys[3],"follow",False,who=who,target=peer,value=1)
            self.event(keys[3],"vote",False,who=who,target=post,value=1)
            self.event(keys[3],"repost",False,who=who,target=post)
            self.event(keys[3],"comment",False,who=who,target=post,text="blocked")
        self.event(keys[4],"block",target="beta",value=0)
        self.event(keys[5],"follow",who="beta",target="alpha",value=1)
        self.event(keys[6],"comment",who="beta",target=keys[0],text="allowed again")

    def test_concurrent_writes(self):
        from concurrent.futures import ThreadPoolExecutor
        def compete(changes):
            def send(pair):
                who,payload=pair
                try:
                    self.request("live", who, payload, method="PATCH")
                    return True
                except AssertionError as err:
                    self.assertIn("401 not found",str(err))
                    return False
            with ThreadPoolExecutor(max_workers=2) as pool:
                self.assertEqual(sum(pool.map(send,changes)),1)
        compete([(u,self.indexed(str(10**15+i),"profile",u,name=n)) for i,(u,n) in
                 enumerate([("alpha","Bella"),("beta","BeLLA")])])
        compete([("alpha",self.article(str(10**15+i),text="a")) for i in [2,3]])
        self.event(str(10**15+4),"post",text="A")
        self.event(str(10**15+5),"post",text="B")
        compete([("alpha",self.indexed(str(10**15+i),"post",text="last")) for i in [6,7]])
        self.assertEqual(len(self.request("live/events", "alpha")),5)


if __name__ == "__main__":
    unittest.main()
