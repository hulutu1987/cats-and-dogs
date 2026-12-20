// Offline browser smoke test: use an isolated Chromium with synthetic data and no network.
"use strict";
const fs = require("node:fs"), assert = require("node:assert/strict");
const {chromium} = require("playwright-core");
const token = Array.from({length: 32}, (_, i) => (i % 16).toString(16)).join(""), local = "http://localhost:8953";
const firebase = "https://catsdogs-example.web.app";
const base = "https://catsdogs-example-default-rtdb.firebaseio.com/live/shared/";
const headers = Object.fromEntries(require("./firebase.json").hosting.headers[0].headers.map(x => [x.key,x.value]));
const pageData = {post:"1800000000000012",name:"一只猫",by:"小狗",note:"也一起去看看吧 🐾",created:1800000000000,
  title:"在山里，和它们一起等日出",lead:"第一缕阳光，落在了猫耳朵上。",text:"我们出门的时候，天还是蓝紫色的。\n到达山顶后，狗狗就安静地坐在它身边。\n\n路线参考 example.org/walk?cat=1&dog=2。"};
(async () => {
  const browser = await chromium.launch({executablePath:process.env.CHROME,headless:true});
  try {
    for (const origin of [firebase,local]) {
      const context = await browser.newContext({viewport:{width:393,height:852}, locale:"zh-CN", timezoneId:"UTC"});
      const page = await context.newPage();
      const errors = [], traffic = [];
      await page.addInitScript(() => {
        Object.defineProperty(navigator, "share", {value:async payload => {window.shared = payload;}});
      });
      let fixture = pageData;
      page.on("pageerror", e => errors.push(e.message));
      page.on("console", m => { if (m.type()==="error" && !m.text().includes("403")) errors.push(m.text()); });
      await page.route("**/*", async route => {
        const req=route.request(), url=new URL(req.url()), path=url.pathname;
        if (url.origin===origin && ["/mark.png","/reader.css","/reader.js","/p/"+token,"/p/invalid"].includes(path)) {
          const key = path.startsWith("/p/") ? "index.html" : path.slice(1);
          return route.fulfill({headers,contentType:{"mark.png":"image/png","reader.js":"text/javascript","reader.css":"text/css","index.html":"text/html"}[key],body:fs.readFileSync(__dirname+"/reader/"+key)});
        }
        traffic.push(url.href);
        if (url.href===(origin===firebase?base:origin+"/p/")+token+".json") {
          assert.ok(!req.headers().authorization && !req.headers().referer);
          return route.fulfill({headers:{"access-control-allow-origin":"*"},status:fixture?200:403,json:fixture});
        }
        return route.abort();
      });
      const link = origin + "/p/" + token;
      await page.goto(link+"?tracking=discard#comment");
      await page.waitForSelector("#post",{timeout:3500});
      assert.equal(await page.locator("#body").innerText(),pageData.text);
      assert.equal(await page.locator("#body a").getAttribute("href"),"https://example.org/walk?cat=1&dog=2");
      assert.equal(await page.locator("#open").getAttribute("href"),"catsdogs://post/"+pageData.post);
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),393);
      if (process.env.READER_SCREENSHOT && origin===firebase) await page.screenshot({path:process.env.READER_SCREENSHOT,fullPage:true});
      assert.equal(await page.locator('meta[property="og:image"]').getAttribute("content"),firebase+"/share-preview.png");
      assert.equal(await page.locator('meta[name="twitter:title"]').getAttribute("content"),pageData.title + " · cats&dogs");
      await page.click("#share");
      assert.deepEqual(await page.evaluate(()=>window.shared), {url:link});
      await context.grantPermissions(["clipboard-read","clipboard-write"]);
      await page.click("#copy");
      await page.waitForSelector("#result:not(:empty)");
      assert.equal(await page.evaluate(()=>navigator.clipboard.readText()),link);
      fixture={...pageData,text:'<img onerror="alert(1)" src=x> javascript:alert(1)',cover:"data:v",name:"<script>",note:"猫"};
      await page.reload();
      await page.waitForSelector("#post");
      assert.equal(await page.locator("#body img,#body a,#name script").count(),0);
      assert.equal(await page.locator("#body").innerText(),fixture.text);
      assert.equal(await page.locator("#cover").getAttribute("src"),null);
      fixture=null;
      await page.reload();
      await page.getByText(/不存在/).waitFor();
      await page.goto(origin+"/p/invalid");
      await page.getByText(/不存在/).waitFor();
      assert.equal(traffic.length,3,JSON.stringify(traffic));
      assert.deepEqual(errors,[]);
      await context.close();
      console.log("PASS reader rendering, routing, clipboard, rejected paths and HTML escaping",origin);
    }
  } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1;});
