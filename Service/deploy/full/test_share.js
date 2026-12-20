"use strict";
const fs = require("node:fs"), vm = require("node:vm"), assert = require("node:assert/strict");
const app = vm.createContext({});
vm.runInContext(fs.readFileSync(__dirname + "/live.js","utf8"),app);
const log = {}, token = Array.from({length: 32}, (_, i) => (i % 16).toString(16)).join("");
let now = 1800000000000;
function put(uid,op,data) {
    const id=String(now * 1000);
    log[id]={uid,op,...data,created:now++};
    return id;
}
function share(id,body={},status=200,publicToken=token,uid="reader") {
    app.liveReset(JSON.stringify({uid}));
    app.liveApply(JSON.stringify({path:"/",data:log}));
    const r=JSON.parse(app.liveRequest(JSON.stringify({path:"/v1/posts/"+id+"/share-link",method:"POST",body,publicToken})));
    assert.equal(r.status,status,JSON.stringify(r.body));
    assert.equal(r.event,undefined);
    if(status===200) assert.equal(r.body.url,"https://catsdogs-example.web.app/p/"+token);
    else assert.equal(r.publicPage,undefined);
    return r.publicPage;
}
put("writer","profile",{name:"猫猫",bio:"not for export",email:"private@example.org"});
put("reader","profile",{name:"小狗"});
const post=put("writer","post",{text:"😺 x.com",deviceModel:"Phone",locationCity:"private",requestId:"private-id"});
const repost=put("reader","repost",{target:post,text:"转发理由"});
put("reader","comment",{target:post,text:"private comment"});
const page={post,source:post,edition:post,text:"😺 x.com",name:"猫猫",created:log[post].created};
assert.deepEqual(share(post,{version:1,cover:"video",authorName:"伪造",title:"伪造"}),page);
assert.deepEqual(share(repost),{...page,post:repost,by:"小狗",note:"转发理由"});
share(post,{},400,"../secret");
share(post,{version:23},409);
share("1800000000000999",{},404);
const edition=put("writer","edit",{target:post,version:1,text:"新文本"});
share(post,{version:1},409);
assert.deepEqual(share(post,{version:2}),{...page,edition,text:"新文本"});
assert.deepEqual(share(repost),{...page,post:repost,by:"小狗",note:"转发理由",edition,text:"新文本"});
const article=put("writer","post",{text:"长文",kind:"long",articleTitle:"标题",articleLead:"摘要",m0:"image",m1:"video",p1:0});
const cover="/9j/AA==";
assert.deepEqual(share(article,{cover}),{post:article,source:article,edition:article,text:"长文",title:"标题",lead:"摘要",created:log[article].created,name:"猫猫",cover});
share(article,{cover:"data:video/mp4;base64,AA=="},400);
share(article,{cover:"/9j/"+"a".repeat(174764)},400);
const video=put("writer","post",{text:"视频",m0:"video"});
assert.equal(share(video,{cover}).cover,undefined);
put("writer","block",{target:"reader",value:1});
for(const target of [post,article,repost,video])share(target,{},404);
console.log("Explicit exports, whitelisted fields, versions, attribution, block and cover checks passed");
