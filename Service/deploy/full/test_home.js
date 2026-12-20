// Synthetic Firebase journal, no network or device credentials.
"use strict";
const fs=require("node:fs"),vm=require("node:vm"),assert=require("node:assert/strict");
const engine=vm.createContext({});
vm.runInContext(fs.readFileSync(__dirname+"/live.js","utf8"),engine);
const DAY=86400000, today=DAY*21000+3600000;
let counter=1800000000000000;
const log={};
function put(uid,op,data={},created=today) {
    const id=String(++counter);
    log[id]={uid,op,...data,created};
    return id;
}
function as(uid) {
    engine.liveReset(JSON.stringify({uid}));
    engine.liveApply(JSON.stringify({path:"/",data:log}));
}
function get(path="/posts", ms=today, method="GET") {
    const result=JSON.parse(engine.liveRequest(JSON.stringify({path:"/v1"+path,serverTimeMs:ms,method})));
    assert.equal(result.status,200,JSON.stringify(result.body));
    return result;
}
function ids(ms=today) {return get("/posts?limit=1",ms).body.homeUpdates.map(p=>p.id);}
for(const uid of ["reader","visitor","frequent","followed","other"])put(uid,"profile",{name:"用户"+uid},today-35*DAY);
const read=[];
for(let n=0;n<3;n++)read.push(put("frequent","post",{text:"散步"+n},today-31*DAY+n));
for(const target of read)put("reader","view",{target},today-DAY);
const a=put("followed","post",{text:"阳光"});
const b=put("followed","repost",{target:a,text:"转发"});
const newest=put("frequent","post",{text:"周末"});
const own=put("reader","post",{text:"自己的帖子"});
put("other","post",{text:"无关动态"});
as("reader");
assert.deepEqual(ids(),[], "one day does not qualify");
assert.equal(get("/posts/"+read[0]+"/view",today-DAY,"PUT").event,undefined);
assert.equal(get("/posts/"+read[0]+"/view",today,"PUT").event.op,"view");
put("reader","view",{target:read[0]});
put("reader","follow",{target:"followed",value:1});
as("reader");
assert.deepEqual(ids(),[newest,b,a,...read.slice().reverse()]);
assert.equal(get("/posts/"+read[0]).body.viewCount,1);
assert.equal(get("/posts/"+read[0]+"/view",today,"PUT").event,undefined);
assert.deepEqual(Object.keys(get().body.homeUpdates[0]).sort(),["authorId","authorName","createdAt","id"]);
assert.deepEqual(ids(today+28*DAY),ids());
assert.deepEqual(ids(today+29*DAY),[b,a],"older than 30 UTC days");
for(const path of ["/posts?mine=1","/posts?topic=cats","/posts?q=x","/posts?cursor="+a,
                   "/posts/"+a,"/users/followed/posts","/me/posts","/notifications"])
    assert.equal(get(path).body.homeUpdates,undefined,path);
as("visitor");
assert.deepEqual(ids(),[],"per-account isolated");
put("visitor","view",{target:read[0]},today-2*DAY);
put("visitor","view",{target:read[0]},today-DAY);
put("visitor","view",{target:read[1]});
as("visitor");
assert.deepEqual(ids(),[],"two different posts do not qualify");
put("reader","follow",{target:"followed",value:0});
put("frequent","block",{target:"reader",value:1});
as("reader");
assert.deepEqual(ids(),[],"unfollow and block immediately hide hints");
for(let n=0;n<3;n++){
    const back=put("other","repost",{target:own,text:"转发我的原文"},today-2*DAY);
    put("reader","view",{target:back},today-n*1000*44000);
}
as("reader");
assert.deepEqual(ids(),[],"my own work in a repost does not count towards reading history");
put("reader","follow",{target:"other",value:1});
const latest=[];
for(let i=0;i<42;i++)latest.unshift(put("other","post",{text:"新动态"}));
put("other","repost",{target:newest,text:"hidden original"});
as("reader");
assert.deepEqual(ids(),latest.slice(0,40));
console.log("PASS home: 30-day window, distinct days and posts, follows, block, pagination, cutoff and account scope");
