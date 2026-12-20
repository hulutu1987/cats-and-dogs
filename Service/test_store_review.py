import hashlib
import io
import json
import os
import sys
from contextlib import closing, contextmanager, redirect_stderr
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen

from api import AGREEMENT_VERSIONS, anonymous
import public_support
import server as service
from server import Server
from storage import connect, initialize


class AccountIdentityHTTPTests(unittest.TestCase):
    @contextmanager
    def service(self):
        with tempfile.TemporaryDirectory() as folder:
            live = Path(folder) / "primary.sqlite"
            initialize(live, "production")
            with Server(("127.0.0.1", 0), live) as server:
                worker = threading.Thread(target=server.serve_forever, daemon=True)
                worker.start()
                try:
                    yield f"http://127.0.0.1:{server.server_port}/v1"
                finally:
                    server.shutdown()
                    worker.join()

    def request(self, endpoint, path, *, store=None, token=None, body=None, status=200):
        headers = {"Content-Type": "application/json"}
        if store:
            headers["X-CatsDogs-Store"] = store
        if token:
            headers["Authorization"] = "Bearer " + token
        encoded = None if body is None else json.dumps(body).encode()
        request = Request(endpoint + path, data=encoded, headers=headers)
        try:
            response = urlopen(request, timeout=5)
        except HTTPError as error:
            response = error
        with response:
            result = json.load(response)
            self.assertEqual(response.status, status, result.get("error"))
            return result

    def test_registration_requires_both_current_agreements_and_rejects_obsolete_clients(self):
        with self.service() as endpoint:
            customer = {"name": "读者", "email": "rules@example.test", "password": "consent-test"}
            current = dict(AGREEMENT_VERSIONS)
            self.request(endpoint, "/auth/register", store="Sandbox", body=customer|current, status=410)
            for versions in ({}, {"termsVersion":"2026-11-30", "privacyVersion":"2026-11-30"},
                             {"termsVersion":"2026-12-17", "privacyVersion":"2026-12-17"},
                             {"termsVersion":current["termsVersion"]}, {"privacyVersion":current["privacyVersion"]},
                             {**current, "termsVersion": "2000-01-01"}, {**current, "privacyVersion": "2099-12-31"}):
                with self.subTest(supplied=versions):
                    error = self.request(endpoint, "/auth/register", body=customer | versions, status=400)
                    self.assertEqual(error["error"],"invalid_request")
            auth = self.request(endpoint, "/auth/register", body=customer | current)
            self.assertNotIn("balance",self.request(endpoint, "/me", token=auth["token"]))


class PublicSiteTest(unittest.TestCase):
    def test_production_rejects_missing_operator_or_contact_before_database_setup(self):
        with tempfile.TemporaryDirectory() as directory:
            args = ["server.py", "--environment", "production", "--db", directory + "/live.sqlite"]
            for operator, email in [("", "help@example.test"), ("负责人", ""), ("负责人", "malformed")]:
                setting = {"CATS_DOGS_OPERATOR":operator, "CATS_DOGS_SUPPORT_EMAIL":email}
                errors = io.StringIO()
                with self.subTest(setting=setting), patch.dict(os.environ,setting), patch.object(sys,"argv",args), \
                     patch.object(service, "initialize", side_effect=AssertionError("unexpected DB setup")), \
                     patch.object(service.os, "umask"), redirect_stderr(errors), self.assertRaises(SystemExit):
                    service.main()
                self.assertIn("CATS_DOGS_SUPPORT_EMAIL", errors.getvalue())
            self.assertEqual(list(Path(directory).iterdir()), [])
        with patch.dict(os.environ, {"CATS_DOGS_OPERATOR":"工作室 A & B", "CATS_DOGS_SUPPORT_EMAIL":"help@example.test"}):
            for render in (public_support.policy, public_support.support_home, public_support.deletion_page):
                html = render()
                self.assertIn("工作室 A &amp; B", html)
                self.assertIn("mailto:help@example.test", html)

    def test_deletion_request_is_a_private_ticket_and_does_not_close_or_disclose_an_account(self):
        with tempfile.TemporaryDirectory() as directory:
            live = Path(directory) / "live.sqlite"
            initialize(live, "production")
            with closing(connect(live)) as db, db:
                db.execute("BEGIN IMMEDIATE")
                account = anonymous(db, "register", {**AGREEMENT_VERSIONS, "name":"读者",
                    "email":"reader@example.test", "password":"request-test"})
            with Server(("127.0.0.1",0), live) as server:
                worker = threading.Thread(target=server.serve_forever,daemon=True)
                worker.start()
                root = f"http://127.0.0.1:{server.server_port}"
                def send(path, form=None, status=200):
                    request = Request(root + path, data=urlencode(form).encode() if form is not None else None)
                    try:
                        response = urlopen(request,timeout=5)
                    except HTTPError as error:
                        response = error
                    with response:
                        self.assertEqual(response.status,status)
                        self.assertEqual(response.headers["Cache-Control"],"no-store")
                        return response.read().decode()
                try:
                    route = "/support/account-deletion"
                    for page in ("/support","/privacy"):
                        self.assertIn('href="' + route + '"', send(page))
                    form = send(route)
                    self.assertIn("<title>删除账号和关联数据 · cats&amp;dogs</title>", form)
                    self.assertNotIn("cats&amp;amp;dogs", form)
                    for label in ("cats&amp;dogs", "无需登录", "删除范围", "90 天", 'name="email"'):
                        self.assertIn(label,form)
                    self.assertNotIn('type="password"',form)
                    send(route, {"email":"invalid"},400)
                    receipts = []
                    for email in ("reader@example.test","absent@example.test"):
                        result = send(route, {"email":email},201)
                        self.assertNotIn(email,result)
                        self.assertIn("账号尚未删除",result)
                        receipt = result.split("<code>")[1].split("</code>")[0]
                        receipts.append(receipt)
                        ticket = send("/support/status", {"receipt":receipt})
                        self.assertIn("请先核实账号归属",ticket)
                        self.assertIn(email,ticket)
                    self.assertNotEqual(*receipts)
                    with closing(connect(live)) as db:
                        self.assertEqual(db.execute("SELECT count(*) FROM anonymous_support").fetchone()[0],2)
                    for receipt in receipts:
                        send("/support/delete", {"receipt":receipt})
                        send("/support/status", {"receipt":receipt},404)
                    req = Request(root + "/v1/me", headers={"Authorization":"Bearer " + account["token"]})
                    with urlopen(req,timeout=5) as response:
                        self.assertEqual(json.load(response)["email"], "reader@example.test")
                finally:
                    server.shutdown()
                    worker.join()

    def test_public_receipt_reply_erasure_expiry_and_privacy(self):
        with tempfile.TemporaryDirectory() as d:
            main=Path(d)/"live.sqlite"
            initialize(main,"production")
            with Server(("127.0.0.1",0),main) as server:
                worker=threading.Thread(target=server.serve_forever,daemon=True); worker.start()
                addr="http://127.0.0.1:"+str(server.server_port)
                def send(path,form=None):
                    req=Request(addr+path,data=urlencode(form).encode() if form else None)
                    try: response=urlopen(req,timeout=3)
                    except HTTPError as error: response=error
                    with response:return response.status,response.read().decode()
                try:
                    html_status,privacy=send("/privacy")
                    self.assertEqual(html_status,200)
                    self.assertIn("本政策适用于 cats&amp;dogs 社区", privacy)
                    self.assertIn("隐私政策版本 " + AGREEMENT_VERSIONS["privacyVersion"], privacy)
                    self.assertIn("社区条款版本 " + AGREEMENT_VERSIONS["termsVersion"], privacy)
                    self.assertNotIn("iPoints", privacy)
                    for disclosure in ("审核人员","个人网站","短动态","长篇","同意时间","删除这份同意记录",
                                       "30 个 UTC 自然日","首页停留阅读","猫猫赞和狗狗赞都表示喜欢","猫狗倾向",
                                       "只有你能在个人资料中看到自己的比例、样本数和阵营","不另存阵营","不能手动选择"):
                        self.assertIn(disclosure,privacy)
                    self.assertIn("查询工单",send("/support")[1])
                    status,page=send("/support/submit",{"message":"账号咨询"})
                    self.assertEqual(status,201)
                    receipt=page.split("<code>")[1].split("</code>")[0]
                    h=hashlib.sha256(receipt.encode()).hexdigest()
                    with closing(connect(main)) as db: db.execute("UPDATE anonymous_support SET reply='已经核对' WHERE receipt_hash=?",(h,))
                    self.assertIn("已经核对",send("/support/status",{"receipt":receipt})[1])
                    self.assertEqual(send("/support/status",{"receipt":"invalid"})[0],404)
                    self.assertEqual(send("/support/delete",{"receipt":receipt})[0],200)
                    self.assertEqual(send("/support/status",{"receipt":receipt})[0],404)
                    old=send("/support/submit",{"message":"到期用例"})[1].split("<code>")[1].split("</code>")[0]
                    with closing(connect(main)) as db: db.execute("UPDATE anonymous_support SET created=0")
                    self.assertEqual(send("/support/status",{"receipt":old})[0],404)
                finally:server.shutdown(); worker.join()
