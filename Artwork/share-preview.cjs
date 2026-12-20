// Render the static, non-post-specific preview fetched by link unfurlers on Firebase Hosting.
// Run with the same playwright-core and CHROME used by Service/deploy/full/test_reader.js.
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require("playwright-core");

(async () => {
  const reader = path.join(__dirname, "../Service/deploy/full/reader");
  const icon = fs.readFileSync(path.join(reader, "mark.png")).toString("base64");
  const browser = await chromium.launch({executablePath: process.env.CHROME, headless:true});
  try {
    const page = await browser.newPage({viewport:{width:1200,height:630}});
    await page.setContent('<!doctype html><html><meta charset="utf-8"><style>'+
      '*{box-sizing:border-box}body{margin:0;background:#ffe343;color:#252037;display:grid;place-items:center;height:630px}'+
      'img{position:absolute;top:0;width:510px;height:510px}b{position:absolute;top:421px;font:950 112px/1.12 -apple-system,BlinkMacSystemFont,sans-serif;letter-spacing:-7px}'+
      'i{font-style:normal;color:#f63564;margin:0 4px}svg{position:absolute;inset:0}</style><body>'+
      '<img src="data:image/png;base64,'+icon+'"><b>cats<i>&amp;</i>dogs</b>'+
      '<svg xmlns="http://www.w3.org/2000/svg" width="1200" height="630" fill="none">'+
      '<defs><g id="shapes"><g fill="#fff8cc"><path d="M278 153Q279 200 325 201Q279 203 278 248Q277 203 231 201Q277 200 278 153M160 362Q161 388 187 389Q161 390 160 416Q159 390 133 389Q159 388 160 362"/></g>'+
      '<g fill="#ffbb36"><circle cx="360" cy="108" r="10"/><circle cx="248" cy="465" r="14"/></g></g></defs>'+
      '<use href="#shapes"/><use href="#shapes" transform="translate(1200 0) scale(-1 1)"/></svg></body></html>');
    await page.screenshot({path:path.join(reader,"share-preview.png")});
  } finally { await browser.close(); }
})().catch(e=>{ console.error(e); process.exitCode = 1; });
