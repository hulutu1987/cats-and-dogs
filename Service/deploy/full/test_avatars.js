// Runs against the same ES5 live.js in JSCore, Rhino and Node. No accounts.
(function(){
    "use strict";
    var log={}, clock=1800000000000;
    function check(ok,message){if(!ok)throw Error(message);}
    function client(uid,path,method,body,status){
        liveReset(JSON.stringify({uid:uid}));
        liveApply(JSON.stringify({path:"/",data:log}));
        var result=JSON.parse(liveRequest(JSON.stringify({method:method||"GET",path:"/v1"+path,body:body||{},
            serverTimeMs:clock,publicToken:"11111111111111111111111111111111"})));
        check(result.status===(status||200),path+" status "+result.status);
        if(result.event){
            result.event.created=clock++;
            log[result.id]=result.event;
        }
        if(result.publicPage)check(!/avatar|cat_03|dog_10|jpeg:/i.test(JSON.stringify(result.publicPage)),"public export");
        return result.body;
    }
    function a(path,method,body,status){return client("apple",path,method,body,status);}
    function b(path,method,body,status){return client("pixel",path,method,body,status);}
    check(a("/auth/register","POST",{name:"Apple",avatar:"cat_03"}).user.avatar==="cat_03","register");
    check(b("/auth/register","POST",{name:"Pixel",avatar:"dog_10"}).user.avatar==="dog_10","register");
    check(a("/auth/login","POST",{avatar:"dog_02"}).user.avatar==="cat_03","login keeps image");
    var first=a("/posts","POST",{text:"原帖",requestId:"avatarPost",visibility:"public"}), path="/posts/"+first.id;
    check(first.authorAvatar==="cat_03","post");
    b("/users/apple/follow","PUT",{postId:first.id});
    check(b("/posts").homeUpdates[0].authorAvatar==="cat_03","home updates");
    check(a("/me/followers").items[0].avatar==="dog_10","connections");
    var reply=b(path+"/comments","POST",{text:"你好",requestId:"avatarReply"});
    check(a(path+"/detail?selected="+reply.id).selected.authorAvatar==="dog_10","comment");
    check(a("/notifications").items[0].actorAvatar==="dog_10","notification");
    var quote=b(path+"/repost","POST",{text:"推荐",requestId:"avatarRepost"});
    check(quote.originalAuthorAvatar==="cat_03" && quote.authorAvatar==="dog_10","repost");
    b("/posts/"+quote.id+"/share-link","POST",{version:1});
    ["dog_00","dog_1","dog_11","cat_00","CAT_01","cat_01 ","/9j/","jpeg:bad",null,7,{}].forEach(function(v){
        check(a("/me","PATCH",{avatar:v},400).error==="invalid_avatar","bad avatar");
    });
    var stats=a("/me").petAffinity;
    ["cat","dog"].forEach(function(kind){
        for(var n=1;n<=10;n++){
            var code=kind+"_"+(n<10?"0":"")+n;
            check(a("/me","PATCH",{avatar:code}).avatar===code,"preset");
            check(b(path).authorAvatar===code && b("/users/apple").avatar===code,"profile and existing post");
        }
    });
    check(JSON.stringify(stats)===JSON.stringify(a("/me").petAffinity),"avatar must not change affinity");
    check(a("/me","PATCH",{bio:"updated"}).avatar==="dog_10","old client");
    check(b("/posts/"+quote.id).originalAuthorAvatar==="dog_10","old repost");
    a("/me","PATCH",{avatar:""});
    check(!b(path).authorAvatar && !b("/me/following").items[0].avatar,"clear and read");
    a("/blocks","POST",{userId:"pixel"});
    check(a("/blocks").items[0].avatar===undefined,"blocked list privacy");
    b("/users/apple","GET",{},404);
    return "PASS avatars: registration, 20 presets, edit, projected history, affinity, clear and privacy";
}());
