"""Populate the loopback-only development instance with two ordinary synthetic accounts."""
import argparse
import base64
import json
import os
from pathlib import Path
import secrets
import urllib.error
import urllib.request

SERVICE = Path(__file__).resolve().parent
ART = SERVICE.parent / "Android" / "app" / "src" / "main" / "res" / "drawable-nodpi"
PEOPLE = {"a": ("溪禾", "画速写，也收集沿路遇见的颜色。"), "b": ("林遥", "散步时总会多看一眼天气。")}
POSTS = [
    ("a", "art_coast", "海岸写生。潮水退去以后，浅滩露出了一道杏色的弧线。"),
    ("b", "art_rain", "雨停之前，在小路旁等了一会儿。把今天这一抹伞面的黄画下来了。"),
    ("a", "art_orchard", "周末的果园。橘子已经转甜了，枝头还留着一点青。"),
]


def call(port, method, route, data, token=None):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(f"http://127.0.0.1:{port}/v1{route}",
                                 json.dumps(data, ensure_ascii=False).encode(), headers, method=method)
    with urllib.request.urlopen(req, timeout=15) as response:
        return json.load(response)


def save_secret(path, value):
    pending = path.with_suffix(".pending")
    with os.fdopen(os.open(pending, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as file:
        json.dump(value, file, ensure_ascii=False, indent=2)
    os.replace(pending, path)


def seed(port):
    local = SERVICE / ".local"
    local.mkdir(mode=0o700, exist_ok=True)
    credentials = local / f"demo-accounts-{port}.json"
    if credentials.exists():
        accounts = json.loads(credentials.read_text())
    else:
        accounts = {key: {"email": f"walk-{key}@catsdogs.example", "password": secrets.token_urlsafe(16)} for key in PEOPLE}
        save_secret(credentials, accounts)
    tokens = {}
    for key, (name, bio) in PEOPLE.items():
        account = accounts[key]
        login = {"email": account["email"], "password": account["password"], "deviceClass": "tablet"}
        try:
            session = call(port, "POST", "/auth/login", login)
        except urllib.error.HTTPError as exc:
            if exc.code != 401:
                raise
            session = call(port, "POST", "/auth/register", {**login, "name": name})
            account["recoveryCode"] = session["recoveryCode"]
            save_secret(credentials, accounts)
        tokens[key] = session["token"]
        call(port, "PATCH", "/me", {"name": name, "bio": bio}, tokens[key])
    posts = []
    pending = []
    for key, image, caption in POSTS:
        data = (ART / (image + ".png")).read_bytes()
        post = call(port, "POST", "/posts", {"requestId": "walk-print-v1-" + image,
                    "text": caption, "visibility": "public", "imageBase64": base64.b64encode(data).decode()}, tokens[key])
        posts.append(post["id"])
        if post.get("moderationStatus")=="pending":
            pending.append(post["id"])
    if pending:
        for token in tokens.values():
            call(port,"POST","/auth/logout",{},token)
        print("原创样例图片已送审，请用本机审核工具检查并批准以下帖子，再原样重跑以补齐示例互动。")
        print(" ".join(pending))
        return
    call(port, "PUT", f"/posts/{posts[0]}/view", {}, tokens["b"])
    call(port, "PUT", f"/posts/{posts[1]}/view", {}, tokens["a"])
    call(port, "PUT", f"/posts/{posts[0]}/reaction", {"value": 1}, tokens["b"])
    call(port, "PUT", f"/posts/{posts[1]}/reaction", {"value": -1}, tokens["a"])
    comment = call(port, "POST", f"/posts/{posts[0]}/comments",
                   {"requestId": "walk-print-v1-seashore-comment", "text": "浅滩的颜色真好看，那天有风吗？"}, tokens["b"])
    call(port, "POST", f"/posts/{posts[0]}/comments", {"requestId": "walk-print-v1-seashore-reply",
         "parentId": comment["id"], "text": "有一点，帆船也是那会儿才出发的。"}, tokens["a"])
    for token in tokens.values():
        call(port, "POST", "/auth/logout", {}, token)
    print(f"已准备两名普通测试用户、三篇原创图文及一组评论回复。测试登录资料位于 {credentials}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=8787)
    seed(parser.parse_args().port)
