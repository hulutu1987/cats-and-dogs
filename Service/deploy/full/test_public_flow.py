"""Integration of the mobile projection and local RTDB export policy. No public credentials."""
import json
from pathlib import Path
import re
import subprocess
import unittest

import test_rules

@unittest.skipUnless(re.fullmatch(r"127\.0\.0\.1:[0-9]{1,5}", test_rules.host), "Local RTDB Emulator required")
class PublicFlow(unittest.TestCase):
    def test_client_export_accepted_only_for_explicit_token(self):
        room = test_rules.RoomRules()
        room.setUp()
        writer, reader = "alpha", "beta"
        photo, repost, token = "1122345678901234", "1122345678901235", "a1"*16
        room.event("1122345678901232","profile",name="小花",bio="private")
        room.event("1122345678901233","profile",who=reader,name="小白")
        room.request("approved/image", "fixture", "aW1hZ2U=")
        room.request("live", writer, room.pair(photo, "aW1hZ2U=", text="散步 🐾",deviceModel="private"), method="PATCH")
        room.event(repost,"repost",who=reader,target=photo,text="再走一次")
        request = {"publicToken":token, "path":"/v1/posts/"+repost+"/share-link", "method":"POST",
                   "body":{"version":1, "cover":"/9j/AA=="}}
        fixture = {"uid":reader,"data":room.request("live/events", reader),"request":request}
        script = """
const fs=require('node:fs'), vm=require('node:vm'), context=vm.createContext({});
const test=JSON.parse(fs.readFileSync(0,'utf8'));
vm.runInContext(fs.readFileSync('live.js','utf8'),context);
context.liveReset(JSON.stringify({uid:test.uid}));
context.liveApply(JSON.stringify({path:'/',data:test.data}));
process.stdout.write(context.liveRequest(JSON.stringify(test.request)));
"""
        response = json.loads(subprocess.check_output(["node","-e",script],input=json.dumps(fixture).encode(),
                                                       cwd=Path(__file__).resolve().parent))
        self.assertEqual(response["status"],200)
        self.assertEqual(response["body"]["url"], "https://catsdogs-example.web.app/p/"+token)
        path = "live/shared/"+token
        room.request(path, allowed=False)
        room.request(path,reader,response["publicPage"])
        actual = room.request(path)
        self.assertEqual(actual["note"],"再走一次")
        self.assertEqual(actual["text"],"散步 🐾")
        self.assertEqual((actual["name"],actual["by"]),("小花","小白"))
        self.assertNotIn("private",json.dumps(actual))
        for private in ["live/shared","live/events", "live/media/"+photo]:
            room.request(private,allowed=False)
