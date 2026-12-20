"use strict";
const fs=require("node:fs"), vm=require("node:vm"), assert=require("node:assert/strict");
const log={};
// All clients in this sequential fixture observe the same clock. Move one
// millisecond per committed write, even on a host that runs both VMs in
// one tick. Keep the suffix constant so uniqueness never relies on luck.
let clock=Date.UTC(2026,11,18,12);
function client(uid){
    const js=vm.createContext({fixtureTime:()=>clock});
    vm.runInContext("Date.now=fixtureTime; Math.random=function(){return 0.5;};",js);
    vm.runInContext(fs.readFileSync(__dirname+"/live.js","utf8"),js);
    js.liveReset(JSON.stringify({uid,email:uid+"@example.com"}));
    function apply(path,data){return JSON.parse(js.liveApply(JSON.stringify({path,data})));}
    apply("/",log);
    function api(path,method="GET",body={},error=200) {
        const r=JSON.parse(js.liveRequest(JSON.stringify({method,body,path:"/v1"+path})));
        assert.equal(r.status,error,path+" "+JSON.stringify(r.body));
        if (r.event) {
            assert.match(r.id,/^[1-9][0-9]{15}$/);
            assert(!log[r.id]);
            log[r.id]=Object.assign({},r.event,{created:clock++});
            for (const c of clients) {
                const result=c.apply("/"+r.id,log[r.id]);
                assert.equal(c.apply("/"+r.id,log[r.id]).revision,result.revision);
            }
        }
        return r.body;
    }
    return {api,apply,js};
}
const clients=[client("Alice"),client("Bob")], a=clients[0].api,b=clients[1].api;
// Bob has received Alice's committed profile before generating his own ID.
// Both independent VMs have the same millisecond and the same random suffix.
const firstTick=clock;
a("/auth/register","POST",{name:"Alice"});
const firstId=String(firstTick*1000+500);
assert.equal(log[firstId].uid,"Alice");
clock=firstTick;
b("/auth/register","POST",{name:"Bob"});
assert.equal(log[firstId].uid,"Alice");
assert.equal(log[String(Number(firstId)+1)].uid,"Bob");
assert.equal(Object.keys(log).length,2);
const msg={requestId:"one",text:"新测试 #cats#",visibility:"public"},post=a("/posts","POST",msg);
assert.equal(a("/posts","POST",msg).id,post.id);
assert.equal(b("/posts?q=cats").items.length,1);
const path="/posts/"+post.id,reply=b(path+"/comments","POST",{text:"hello"});
assert.equal(a(path+"/detail?selected="+reply.id).selected.text,"hello");
b(path+"/reaction","PUT",{value:1});
assert.equal(a(path).likes,1);
b(path+"/reaction","PUT",{value:-1});
assert.equal(a(path).likes,0); assert.equal(a(path).dislikes,1);
assert.equal(a("/notifications").items.length,2);
b("/users/Alice/follow","PUT",{postId:post.id});
assert.equal(a("/me/followers").items[0].name,"Bob");
assert.equal(b("/me/following?q=ali").items.length,1);
b(path+"/view","PUT");
assert.equal(a(path).viewCount,1);
const ref=b(path+"/repost","POST",{text:"nice"});
assert.equal(ref.originalId,post.id);
assert.equal(ref.originalAuthorName,"Alice");
assert.equal(a("/posts").items.length,2);
assert(a("/me").petAffinity);
assert.equal(a("/posts/quote","POST",{kind:"standard"}).remaining,2);
assert(a("/trends"));assert.equal(client("Bob").api(path).myReaction,-1);
a("/posts","POST",{text:"secret",visibility:"private"},400);
assert.equal(a("/posts/quote","POST",{kind:"long"}).remaining,1);
a("/posts","POST",{attachments:[{kind:"video"}]},400);
const changed=a(path,"PATCH",{text:"edited",version:1});
assert.equal(changed.version,2);
assert.equal(b("/posts/"+ref.id).text,"edited");
console.log("OK",Object.keys(log).length,"events, including duplicate delivery and replay");
const pic=a("/posts","POST",{text:"Test",attachments:[{kind:"image",dataBase64:"iVBORw0KGgoAAA"}]});
assert.equal(JSON.parse(clients[1].js.liveRequest(JSON.stringify({path:pic.imagePath}))).mediaId,pic.id);
const audio=b(path+"/comments","POST",{text:"voice",audioBase64:"dummy"});
assert.equal(JSON.parse(clients[0].js.liveRequest(JSON.stringify({path:audio.audioPath}))).mediaId,audio.id);
// Votes on different targets may have the same sender and recipient.
// Switching or cancelling one must preserve the other notification.
const second=a("/posts","POST",{text:"unrelated"});
b("/posts/"+second.id+"/reaction","PUT",{value:1});
b(path+"/reaction","PUT",{value:1});
b(path+"/reaction","PUT",{value:0});
const votes=a("/notifications").items.filter(n=>n.kind==="like" || n.kind==="dislike");
assert.deepEqual(votes.map(n=>n.postId),[second.id]);
assert.equal(client("Alice").api("/notifications").items.length,a("/notifications").items.length);
const newest=Object.keys(log).pop();
const reverse=Object.fromEntries(Object.entries(log[newest]).reverse());
const stamp=clients[0].apply("/"+newest,reverse);
assert.equal(stamp.revision,Object.keys(log).length);
assert.equal(a("/posts/"+second.id).likes,1);
console.log("OK: reordered duplicate receipts, isolated notifications, replay");
// Bob has two free slots left. A mismatch must take the reviewed upload path.
function reuse(cachedImage) {
    return JSON.parse(clients[1].js.liveRequest(JSON.stringify({path:"/v1/posts",method:"POST",
        body:{attachments:[{kind:"image",dataBase64:"iVBORw0KGgoAAA"}]},cachedImage})));
}
for (const cached of [{id:pic.id,data:"different"},{id:post.id,data:"iVBORw0KGgoAAA"},
                      {id:audio.id,data:"iVBORw0KGgoAAA"},{id:"unknown",data:"iVBORw0KGgoAAA"}]) {
    const result=reuse(cached);
    assert.equal(result.event.imageRef,undefined);
    assert.equal(result.blob,"iVBORw0KGgoAAA");
}
const reused=reuse({id:pic.id,data:"iVBORw0KGgoAAA"});
assert.equal(reused.event.imageRef,pic.id);
assert.equal(reused.blob,undefined);
assert.equal(reused.event.blob,undefined);
assert.equal(reused.body.imagePath,pic.imagePath);
assert.notEqual(reused.id,pic.id);
assert(!log[reused.id]);
log[reused.id]=Object.assign({},reused.event,{created:clock++});
for (const c of clients) c.apply("/"+reused.id,log[reused.id]);
assert.equal(a("/posts/"+reused.id).attachments[0].id,reused.id);
assert.equal(client("Alice").api("/posts/"+reused.id).imagePath,pic.imagePath);
assert.equal(b("/posts/quote","POST",{}).remaining,1);
console.log("OK: immutable media reference, distinct identity, cold replay and normal quota");

// Formal limits are independent. A retried success can still be recovered
// even with no slots left; changing the original type never bypasses a cap.
assert.equal(a("/posts/quote","POST",{}).allowed,false);
const longText="长".repeat(20000);
const cover={kind:"image",dataBase64:"iVBORw0KGgoAAA=="};
const article={text:longText,kind:"long",requestId:"week-one",articleTitle:"一只猫",articleLead:"早上好",attachments:[cover]};
for(const invalid of [{text:" "},{articleTitle:""},{articleLead:""},{attachments:[]},
                       {attachments:[{kind:"video",dataBase64:"dmlkZW8="}]},{mediaParagraphs:[1]}])
    a("/posts","POST",{...article,...invalid},400);
const long=a("/posts","POST",article);
assert.equal(long.articleTitle,article.articleTitle);
assert.equal(long.layout,"stack");
assert.deepEqual(long.mediaParagraphs,[]);
assert.equal(b("/posts?q="+encodeURIComponent("一只猫")).items[0].id,long.id);
assert.equal(long.kind,"long");
assert.equal(a("/posts","POST",{text:longText,kind:"long",requestId:"week-one"}).id,long.id);
assert.equal(a("/posts","POST",msg).id,post.id);
assert.equal(a("/posts/quote","POST",{kind:"long"}).remaining,0);
assert.equal(a("/posts/quote","POST",{kind:"long",postId:long.id}).allowed,true);
for (const kind of ["long","standard"])
    assert.equal(a("/posts","POST",{text:"full",kind},429).error,"quota_exhausted");
a("/posts/"+long.id,"PATCH",{text:"converted",kind:"standard",version:1},400);
assert.equal(a("/posts/"+long.id,"PATCH",{text:"revised",kind:"long",version:1}).kind,"long");
assert.equal(b("/posts/quote","POST",{kind:"long"}).allowed,true);
a("/me/wallet","GET",{},501);
assert(!("balance" in a("/me")));
assert(!("cost" in a("/posts/quote","POST",{})));
assert(a("/me/name-availability?name=ALICE").available);
assert(!b("/me/name-availability?name=alice").available);
assert.equal(b("/me","PATCH",{name:" ALIce "},409).error,"nickname_taken");
a("/me","PATCH",{name:"   ",city:"Berlin"},400);
a("/me","PATCH",{name:"A#B"},400);
a("/me","PATCH",{name:"A",website:"javascript:alert(1)"},400);
a("/me","PATCH",{name:" 小猫   Kai ",city:"Berlin",website:"https://example.org/me",bio:"Hi"});
assert.equal(b("/users/Alice").name,"小猫 Kai");
assert.equal(b(path).authorName,"小猫 Kai");
assert.equal(b("/users/Alice").city,"Berlin");
assert.equal(b("/users/Alice").website,"https://example.org/me");
assert(!b("/me/name-availability?name="+encodeURIComponent("小猫 KAI")).available);
assert(b("/me/name-availability?name=Alice").available);
a("/users/Bob/follow","PUT");
assert(a("/me").isFollowing===false);
assert.equal(b("/me").followerCount,1);
a("/blocks","POST",{userId:"Bob"});
assert.equal(a("/blocks").items[0].id,"Bob");
assert.equal(a("/me").followingCount,0);
assert.equal(b("/me").followerCount,0);
assert.equal(b("/posts").items.filter(p=>p.authorId==="Alice"||p.originalAuthorId==="Alice").length,0);
assert.equal(a(path).commentCount,0);
assert.equal(a("/notifications").items.length,0);
b(path,"GET",{},404);
b("/users/Alice/follow","PUT",{},404);
a("/blocks","POST",{userId:"Alice"},400);
assert.equal(b("/posts/quote","POST",{}).remaining,1);
a("/blocks/Bob","DELETE");
assert.equal(a("/blocks").items.length,0);
assert.equal(a("/me").followingCount,0);
assert.equal(b("/me").followingCount,0);
assert.equal(b(path).authorName,"小猫 Kai");
const now=clock;
for(const [kind,span] of [["standard",86400],["long",604800]]){
    const q=a("/posts/quote","POST",{kind});
    assert.equal(q.resetAt%span,kind==="long"?345600:0);
    assert(q.resetAt*1000>now && q.resetAt*1000<=now+span*1000);
    clock=q.resetAt*1000+span*2000;
    assert.equal(a("/posts/quote","POST",{kind}).remaining,kind==="long"?1:3);
    clock=now;
}
console.log("OK: quotas, UTC reset boundaries, retries, nickname conflict, profiles, blocking and unblock");

// Also exercise the identical ES5 fixture used by JavaScriptCore and Rhino.
const projection=vm.createContext({});
vm.runInContext(fs.readFileSync(__dirname+"/live.js","utf8"),projection,{filename:"live.js"});
console.log(vm.runInContext(fs.readFileSync(__dirname+"/test_projection.js","utf8"),projection,{filename:"test_projection.js"}));
console.log(vm.runInContext(fs.readFileSync(__dirname+"/test_search.js","utf8"),projection,{filename:"test_search.js"}));
console.log(vm.runInContext(fs.readFileSync(__dirname+"/test_avatars.js","utf8"),projection,{filename:"test_avatars.js"}));
