"""Offline migration and end-to-end renderer-to-rule tests, for the RTDB emulator only."""
import json
import base64
from pathlib import Path
import subprocess
import time
import unittest
from urllib.parse import quote

from index_history import indexes
import test_rules as fixture


def key(n):
    return str(10**15+n)


def history():
    journal = {}
    for n,name in [(0,"alpha"),(1,"beta")]:
        journal[key(n)] = dict(uid=name, op="profile", name=name, created=1)
    today=int(time.time()//86400)*86400000
    for n in range(2,5):
        journal[key(n)] = dict(uid="alpha",op="post",text="existing",created=today+n,requestId="existing-"+str(n))
    return {"events":journal, "media":{key(99):"untouched"}}


class Migration(unittest.TestCase):
    def test_derived_indexes(self):
        source = history()
        snapshot=json.dumps(source)
        index=indexes(source)
        self.assertEqual(snapshot,json.dumps(source))
        self.assertEqual(set(index["limits"]["alpha"]), {"s1","s2","s3"})
        self.assertEqual(len(index["receipts"]["alpha"]["post"]),3)
        self.assertEqual(index["names"],{"alpha":"alpha","beta":"beta"})
        with self.assertRaises(ValueError):
            indexes({**source,**index})
        source["events"][key(1)]["name"]="ALPHA"
        with self.assertRaises(ValueError):
            indexes(source)


@unittest.skipUnless(not getattr(fixture.RoomRules, "__unittest_skip__", False), "Local RTDB Emulator required")
class LiveApp(unittest.TestCase):
    def setUp(self):
        self.db=fixture.RoomRules()
        self.db.setUp()
        self.db.request("live","fixture",history())
        self.db.request("live","fixture",indexes(history()),method="PATCH")

    def client(self, who, path, method="GET", body=None, status=200, *, server_ms=None):
        old = self.db.request("live/events",who)
        program = """
const vm=require('node:vm'),fs=require('node:fs');
const ctx=vm.createContext({});
vm.runInContext(fs.readFileSync('live.js','utf8'),ctx);
const [uid,data,request]=JSON.parse(fs.readFileSync(0,'utf8'));
ctx.liveReset(JSON.stringify({uid}));
ctx.liveApply(JSON.stringify({path:'/',data}));
process.stdout.write(ctx.liveRequest(JSON.stringify(request)));
"""
        req = dict(path="/v1"+path,method=method,body=body or {})
        if server_ms is not None:
            req["serverTimeMs"] = server_ms
        proc=subprocess.run(["node","-e",program],input=json.dumps([who,old,req]),text=True,
                            stdout=subprocess.PIPE,check=True,cwd=Path(__file__).parent)
        result=json.loads(proc.stdout)
        self.assertEqual(result['status'],status)
        if 'event' in result:
            update={"events/"+result['id']:result['event'],**result.get('extraWrites',{})}
            if 'blob' in result:
                update["media/"+result['id']]=result['blob']
            self.db.request("live",who,update,method='PATCH',silent=True)
        if "mediaId" in result:
            return result["mediaId"]
        return result["body"]

    def test_avatar_round_trip_with_legacy_clients(self):
        photo = "jpeg:" + base64.b64encode((Path(__file__).resolve().parents[2] /
                                           "test_media/avatar.jpg").read_bytes()).decode()
        self.client("alpha", "/me", "PATCH", dict(bio="bio", city="city", website="https://example.com"))
        updated = self.client("alpha", "/me", "PATCH", {"avatar": photo})
        self.assertEqual(updated["avatar"], photo)
        self.assertEqual((updated["name"], updated["city"], updated["bio"], updated["website"]),
                         ("alpha", "city", "bio", "https://example.com"))
        self.assertEqual(self.client("beta", "/users/alpha")["avatar"], photo)
        for invalid in ["cat_11", "dog_00", {}, None, photo[:-4], photo.replace("/9j/", "/9j#")]:
            self.client("alpha", "/me", "PATCH", {"avatar": invalid}, 400)
        self.client("alpha", "/me", "PATCH", {"name": "new name"})
        rows = self.db.request("live/events", "alpha")
        self.assertEqual(sum("avatar" in record for record in rows.values()), 1)
        self.assertEqual(self.client("beta", "/posts").get("items")[0]["authorAvatar"], photo)
        self.client("alpha", "/me", "PATCH", {"avatar": ""})
        self.assertNotIn("authorAvatar", self.client("beta", "/posts")["items"][0])
        self.assertNotIn("avatar", self.client("alpha", "/me"))

    def assert_shared_boards(self, first, other):
        # Only the per-viewer recommendations may vary within one window.
        for board in (first, other):
            suggestions = board["searchSuggestions"]
            self.assertEqual(len(suggestions), min(8, len(board["items"])))
            self.assertEqual(len({item["topic"] for item in suggestions}), len(suggestions))
            for item in suggestions:
                self.assertIn(item, board["items"])
        self.assertEqual({**first, "serverTime": other["serverTime"],
                          "searchSuggestions": other["searchSuggestions"]}, other)

    def test_search_topics_and_private_suggestion_order(self):
        cut = int(time.time()//600)*600000
        a, b = "alpha", "beta"
        self.db.request("live/events","fixture",{
            key(2):dict(op="post",uid=a,text="#山谷# 小花猫",created=cut-9000),
            key(3):dict(op="post",uid=a,text="#山谷# 夜色",created=cut-8000),
            key(4):dict(op="post",uid=a,text="#海岸# 星光",created=cut-7000),
            key(10):dict(op="view",uid=b,target=key(4),created=cut-1)
        },method="PATCH")
        author = self.client(a,"/trends",server_ms=cut)
        reader = self.client(b,"/trends",server_ms=cut)
        self.assert_shared_boards(author,reader)
        self.assertEqual(author["items"][0]["topic"], "海岸")
        self.assertEqual(author["searchSuggestions"][0]["topic"], "山谷")
        self.assertEqual(reader["searchSuggestions"][0]["topic"], "海岸")
        self.client(b,"/posts/"+key(2)+"/reaction","PUT",dict(value=-1))
        self.assertEqual(self.client(b,"/trends",server_ms=cut), reader)
        last=max(e["created"] for e in self.db.request("live/events",b).values())
        after=self.client(b,"/trends",server_ms=(last//600000+1)*600000)
        self.assertEqual(after["searchSuggestions"][0]["topic"], "山谷")
        search="/posts?q="+quote("＃小猫 ＡＬＰＨＡ")
        self.assertEqual([post["id"] for post in self.client(b,search)["items"]],[key(2)])
        self.client(a,"/blocks","POST",dict(userId=b))
        self.assertEqual(self.client(b,search)["items"],[])
        self.assertEqual(self.client(b,"/trends",server_ms=cut)["searchSuggestions"],[])

    def test_gallery_replay_cover_video_edit_and_boards(self):
        a,b="alpha","beta"
        photo="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        movie=base64.b64encode((Path(__file__).resolve().parents[2]/"test_media/coast.mp4").read_bytes()).decode()
        self.db.request("approved/image","fixture",photo)
        self.db.request("approved/videos/0","fixture",movie)
        cover = dict(kind="image",dataBase64=photo)
        video = dict(kind="video",dataBase64=movie)
        picture = self.client(b,"/posts","POST",dict(text="第一行\n第二行",layout="grid9",attachments=[cover]*9))
        pid = picture["id"]
        self.assertEqual([a["path"] for a in picture["attachments"]],
                         ["/v1/media/"+pid+"/items/"+str(n) for n in range(9)])
        self.assertEqual(self.client(a,"/posts/"+pid)["attachments"],picture["attachments"])
        for layout in ["grid4","grid6","horizontal"]:
            refs = [{"id":asset["id"]} for asset in reversed(picture["attachments"])]
            picture = self.client(b,"/posts/"+pid,"PATCH",
                                  dict(version=picture["version"],text=picture["text"],layout=layout,attachments=refs))
            self.assertEqual([x["id"] for x in picture["attachments"]],[a["id"] for a in refs])
            self.assertEqual(self.client(a,"/posts/"+pid)["layout"],layout)
        self.client(b,"/posts/"+pid,"PATCH",dict(text="new",attachments=[refs[0]]*2,version=4),400)
        self.client(a,"/posts/"+pid+"/reaction","PUT",dict(value=1))
        long = self.client(a,"/posts","POST",dict(kind="long",text="段落一\n段落二",mediaParagraphs=[1,2],
                           layout="grid9",articleTitle="封面测试",articleLead="前文",attachments=[cover,video,cover]))
        route = "/posts/"+long["id"]
        item = self.client(b,route+"/detail")["post"]
        self.assertEqual([a["kind"] for a in item["attachments"]],["image","video","image"])
        self.assertEqual(item["mediaParagraphs"],[1,2])
        self.assertEqual(item["layout"],"stack")
        url = item["attachments"][1]["path"]
        self.assertEqual(self.client(b,url[3:]),item["id"])
        self.assertEqual(self.db.request("live/gallery/"+long["id"]+"/1",b),movie)
        shared = self.client(b,route+"/repost","POST",dict(text="分享"))
        self.assertEqual(shared["articleTitle"],"封面测试")
        self.assertEqual(shared["kind"],"long")
        self.client(b,route+"/reaction","PUT",dict(value=-1))
        journal=self.db.request("live/events",a)
        published=journal[pid]["created"]
        same=self.client(a,"/trends",server_ms=published)
        self.assertNotIn(pid,[x["postId"] for x in same["shortPosts"]])
        cut=(max(x["created"] for x in journal.values())//600000+1)*600000
        rows=self.client(b,"/trends",server_ms=cut)
        later=self.client(a,"/trends",server_ms=cut+599999)
        self.assertEqual(rows["updatedAt"],cut//1000)
        self.assertEqual(rows["nextRefreshAt"],cut//1000+600)
        self.assert_shared_boards(rows,later)
        self.assertEqual(rows["shortPosts"][0],dict(postId=pid,authorName=b,title="第一行",score=8,catLikes=1,dogLikes=0))
        self.assertEqual(rows["longPosts"],[dict(postId=long["id"],authorName=a,title="封面测试",score=8,
                                                catLikes=0,dogLikes=1,coverPath=item["imagePath"])])
        self.client(a,route,"PATCH",dict(version=1,text="新正文",articleTitle="新标题",
                                         attachments=[cover,dict(id=item["attachments"][1]["id"])],mediaParagraphs=[0]))
        again=self.client(b,"/posts/"+shared["id"])
        self.assertEqual(again["articleTitle"],"新标题")
        self.assertNotEqual(again["imagePath"],item["imagePath"])
        self.assertEqual(again["mediaParagraphs"],[0])
        self.assertEqual(again["attachments"][1]["path"],url)
        self.client(b,item["imagePath"][3:],status=404)
        self.client(a,"/blocks","POST",dict(userId=b))
        self.assertEqual(self.client(b,"/trends",server_ms=cut)["longPosts"],[])
        self.client(b,url[3:],status=404)

    def test_previous_window_vote_replay_and_access(self):
        # Only this disposable emulator namespace receives a seeded prior
        # window. Every new interaction below is committed by the RTDB rules.
        a,b,pid="alpha","beta",key(2)
        cut=int(time.time()//600)*600000
        self.db.request("live/events","fixture",{
            pid:dict(op="post",uid=a,text="#before#",created=cut-5000),
            key(10):dict(op="vote",uid=b,target=pid,value=1,created=cut-1)
        },method="PATCH")
        early=self.client(a,"/trends",server_ms=cut)
        self.assertEqual(early["cats"][0]["topic"],"before")
        self.client(b,"/posts/"+pid+"/reaction","PUT",dict(value=-1))
        self.client(b,"/posts/"+pid+"/view","PUT")
        last=max(row["created"] for row in self.db.request("live/events",a).values())
        self.assertGreaterEqual(last,cut)
        late=self.client(b,"/trends",server_ms=cut+599999)
        self.assert_shared_boards(early,late)
        self.client(a,"/posts/"+pid,"PATCH",dict(version=1,text="#after#"))
        changed=self.client(b,"/trends",server_ms=cut+599999)
        self.assertNotIn("before",json.dumps(changed))
        self.assertEqual(changed["shortPosts"][0]["title"],"#after#")
        self.assertEqual(changed["shortPosts"][0]["catLikes"],1)
        self.assertEqual(changed["shortPosts"][0]["dogLikes"],0)
        self.client(a,"/blocks","POST",dict(userId=b))
        self.assertEqual(self.client(b,"/trends",server_ms=cut+599999)["shortPosts"],[])
        self.client(a,"/blocks/beta","DELETE")
        restored=self.client(b,"/trends",server_ms=cut+599999)
        self.assertEqual(restored["shortPosts"],changed["shortPosts"])
        last=max(row["created"] for row in self.db.request("live/events",a).values())
        next_cut=(last//600000+1)*600000
        later=self.client(a,"/trends",server_ms=next_cut)
        self.assertEqual(later["dogs"][0]["topic"],"after")
        self.assertEqual(later["cats"],[])
        self.assertEqual(later["shortPosts"][0]["score"],8)

    def test_full_public_contract(self):
        a,b="alpha","beta"
        self.client(a,"/posts","POST",dict(text="fourth"),429)
        self.assertEqual(self.client(a,"/posts","POST",dict(text="existing",requestId="existing-2"))["id"],key(2))
        self.db.request("approved/image","fixture","Y292ZXI=")
        first=self.client(a,"/posts","POST",dict(kind="long",text="长"*20000,requestId="long-1",
                          articleTitle="长文",articleLead="前文",attachments=[dict(kind="image",dataBase64="Y292ZXI=")]))
        self.client(a,"/posts","POST",dict(kind="long",text="second"),429)
        self.client(a,"/posts/"+first['id'],"PATCH",dict(kind="long",version=1,text="edited",requestId="edit-1"))
        self.assertEqual(self.client(b,"/posts/"+first['id'])["text"],"edited")
        self.client(a,"/me","PATCH",dict(name="小猫   Alexis",bio="Hello",city="上海",website="https://example.org"))
        self.client(b,"/me","PATCH",dict(name="小猫  ALEXIS"),409)
        self.assertEqual(self.client(b,"/users/alpha")["city"],"上海")
        self.client(b,"/me","PATCH",dict(name="Alpha"))
        self.client(b,"/users/alpha/follow","PUT")
        self.client(a,"/blocks","POST",dict(userId=b))
        self.assertEqual(self.client(b,"/posts")["items"],[])
        self.client(a,"/blocks/beta","DELETE")
        self.assertEqual(len(self.client(b,"/posts")["items"]),4)
        self.assertEqual(self.client(a,"/me")["followerCount"],0)
        self.assertEqual(self.db.request("live/media","fixture"),history()['media'])


if __name__=="__main__":
    unittest.main()
