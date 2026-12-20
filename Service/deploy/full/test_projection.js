// ES5 offline smoke for JavaScriptCore and interpreted Rhino. The event fixture
// represents already approved samples. No remote connections or accounts.
(function() {
    "use strict";
    function check(ok, reason) { if(!ok)throw Error(reason); }
    var clock=1800000000250, originalClock=Date.now, originalRandom=Math.random;
    Date.now=function(){return clock;};
    Math.random=function(){return 0.5;};
    var log={}, images=[], owner="alice", previous;
    function apply(path,data){liveApply(JSON.stringify({path:path,data:data}));}
    function actor(uid){liveReset(JSON.stringify({uid:uid}));apply("/",log);}
    function call(path,method,body) {
        var result=JSON.parse(liveRequest(JSON.stringify({path:"/v1"+path,method:method||"GET",body:body||{},
            serverTimeMs:path==="/trends"?clock:undefined})));
        check(result.status===200,path+" "+JSON.stringify(result.body));
        if(result.event){
            check(!log[result.id],"duplicate event ID");
            result.event.created=clock++;
            log[result.id]=result.event;
            apply("/"+result.id,result.event);
        }
        previous=result;
        return result.body;
    }
    function ranking(ms){
        var result=JSON.parse(liveRequest(JSON.stringify({path:"/v1/trends",serverTimeMs:ms})));
        check(result.status===200,"trends response");
        return result.body;
    }
    function boards(t){return JSON.stringify([t.items,t.cats,t.dogs,t.shortPosts,t.longPosts]);}
    function restrictions(){
        // Synthetic moderation and privacy states for the shared scope logic.
        // The invitation room itself currently accepts public posts only.
        var start=1800000000;
        var old={me:"viewer",posts:{
            "1":{authorId:"a",kind:"long",articleTitle:"#private#",imagePath:"/old-cover",createdAt:start-6},
            "2":{authorId:"b",originalId:"1",commentary:"#shared#",createdAt:start-5}
        },comments:{
            "3":{postId:"1",authorId:"c"},"4":{postId:"1",authorId:"d",parentId:"3"}
        },votes:{"1":{e:1}}};
        function clone(){return JSON.parse(JSON.stringify(old));}
        function rank(current){return liveTrends(old,start+35,current);}
        check(rank(clone()).longPosts[0].score===14,"baseline includes two commenters and a vote");
        var current=clone();
        current.comments["3"].deleted=true;
        check(rank(current).longPosts[0].score===8,"hidden parent removes descendant points");
        current.suspensions={e:true};
        check(rank(current).longPosts[0].score===2 && !rank(current).cats.length,"suspended actor cannot contribute to heat");
        [function(s){s.posts["1"].visibility="private";},
         function(s){s.posts["1"].moderationStatus="rejected";},
         function(s){s.posts["1"].deleted=true;},
         function(s){s.suspensions={a:true};},
         function(s){delete s.posts["1"];}].forEach(function(hide){
            var s=clone();hide(s);
            check(boards(rank(s))==="[[],[],[],[],[]]","restricted original revokes all summaries and reposts");
        });
    }
    function windows(){
        var cut=1800000000000, week=604800000, serial=1000000000000000;
        var low="9007199254740992", high="9007199254740993";
        log={};actor("alice");
        function add(uid,op,offset,fields,key){
            var id=key||String(++serial), e=fields||{};
            e.uid=uid;e.op=op;e.created=cut+offset;
            log[id]=e;apply("/"+id,e);
            return id;
        }
        function at(rows,id){return rows.filter(function(row){return row.postId===id;})[0];}
        ["alice","bob","kai","lee"].forEach(function(name){add(name,"profile",-week-2000,{name:name});});
        add("alice","post",-week-1,{text:"expired"});
        var edge=add("bob","post",-week,{text:"seven days"});
        // Two 16-digit IDs with identical IEEE-754 representations must not
        // depend on insertion order on an RTDB reconnect.
        var strip=add("alice","post",-9000,{text:"横排 #海边#",layout:"horizontal",m0:"image",m1:"image"},low);
        add("bob","post",-9000,{text:"四格 #海边#",layout:"grid4",m0:"image"},high);
        add("kai","view",-8000,{target:low});
        add("kai","view",-7999,{target:high});
        var cat=add("alice","post",-6000,{text:"#猫咪#"});
        var dog=add("bob","post",-5500,{text:"#狗狗#"});
        add("bob","vote",-5000,{target:cat,value:1});
        add("alice","vote",-4999,{target:dog,value:-1});
        add("kai","comment",-4800,{target:cat,text:"before"});
        var earliest=add("lee","post",-1,{text:"last millisecond"});
        clock=cut+19000;
        var early=ranking(cut);
        check(early.updatedAt===cut/1000 && early.serverTime===cut/1000 && early.nextRefreshAt===cut/1000+600,"UTC cut");
        check(early.shortPosts.length===6 && early.shortPosts[2].postId===high && early.shortPosts[3].postId===strip,"exact tie order");
        check(at(early.shortPosts,edge) && at(early.shortPosts,earliest),"inclusive lower and exclusive upper limits");
        check(at(early.shortPosts,cat).score===11 && early.cats.length===1 && early.dogs.length===1,"initial interactions");
        var gallery=add("kai","post",0,{text:"新图集",layout:"grid9",m0:"image",m1:"image",m2:"image"});
        add("alice","vote",1,{target:dog,value:0});
        add("bob","vote",2,{target:cat,value:-1});
        add("kai","repost",10,{target:cat,text:"#转发话题#"});
        add("lee","comment",20,{target:dog,text:"later"});
        add("bob","view",15696,{target:low});
        check(call("/revision").trendAccess===early.trendAccess,"ordinary events leave the board valid");
        check(boards(ranking(cut+20000))===boards(early),"no drift after a view at +15.696s");
        // Cold start of a different account at the end of the same UTC window,
        // with a phone clock already in the next window.
        clock=cut+618999;actor("bob");
        var late=ranking(cut+599999);
        check(late.serverTime===cut/1000+599 && late.clockSource==="server" && late.updatedAt===early.updatedAt,"server wins over skew");
        check(boards(late)===boards(early),"all five boards stable for a different first read time and account");
        var fallback=ranking();
        check(fallback.clockSource==="fallback" && fallback.nextRefreshAt-fallback.serverTime===3 &&
              boards(fallback)===boards(early),"uncalibrated lower bound and 3-second retry");
        check(boards(ranking("invalid"))===boards(early),"invalid calibration");
        var next=ranking(cut+600000);
        check(next.updatedAt===cut/1000+600 && next.nextRefreshAt===cut/1000+1200,"next UTC cut");
        check(!at(next.shortPosts,edge) && at(next.shortPosts,gallery) && next.shortPosts.length===6,"new gallery, no repost duplicate, seven-day expiry");
        check(at(next.shortPosts,strip).score===4 && next.shortPosts[2].postId===strip,"next window moves viewed post");
        check(!next.cats.length && next.dogs[0].topic==="猫咪" && at(next.shortPosts,dog).score===5,"switch, cancellation and comment");
        var priorStamp=next.trendAccess;
        var delayed=add("kai","view",599999,{target:earliest});
        var repaired=ranking(cut+600100);
        check(repaired.trendAccess!==priorStamp && /^[0-9a-f]{32}$/.test(repaired.trendAccess) &&
              at(repaired.shortPosts,earliest).score===3,"late pre-boundary event invalidates native snapshot");
        apply("/"+delayed,log[delayed]);apply("/",log);
        check(ranking(cut+600200).trendAccess===repaired.trendAccess,"echo and exact reconnect have no effect");
        delete log[earliest];apply("/",log);
        var pruned=ranking(cut+600300);
        check(!at(pruned.shortPosts,earliest) && pruned.trendAccess!==repaired.trendAccess,"authoritative snapshot removal");
        var pending=String(++serial);
        apply("/"+pending,{uid:"alice",op:"post",text:"uncommitted",created:{".sv":"timestamp"}});
        check(boards(ranking(cut+600400))===boards(pruned),"unresolved timestamp is never sampled");
        add("alice","block",600500,{target:"bob",value:1});
        var hidden=ranking(cut+600600);
        check(!at(hidden.shortPosts,strip) && !at(hidden.shortPosts,cat) && !hidden.dogs.length &&
              !/猫咪|转发话题/.test(boards(hidden)),"revoked posts, reposts and camps");
        check(boards(ranking(cut+1200000))===boards(hidden),"still hidden at next cut");
        add("alice","block",1200100,{target:"bob",value:0});
        var restored=ranking(cut+1200200);
        check(boards(restored)===boards(pruned),"unblock restores pre-boundary history immediately");
        actor("alice");
        var beforeEdit=ranking(cut+1200300);
        add("alice","edit",1200400,{target:cat,version:1,text:"改名 #新话题#"});
        add("alice","profile",1200500,{name:"new name"});
        var edited=ranking(cut+1200600);
        check(at(edited.shortPosts,cat).authorName==="new name" && at(edited.shortPosts,cat).title==="改名 #新话题#" &&
              at(edited.shortPosts,cat).score===at(beforeEdit.shortPosts,cat).score,"current title and identity, frozen heat");
        check(!/猫咪/.test(boards(edited)) && !/新话题/.test(JSON.stringify(edited.items)) &&
              /新话题/.test(JSON.stringify(ranking(cut+1800000).items)),"retire stale topics, defer new tags");
    }
    try {
        // Simulate two peer events already delivered in this same millisecond.
        var taken=clock*1000+500;
        log[String(taken)]={uid:"one",op:"profile",name:"One",created:clock};
        log[String(taken+1)]={uid:"two",op:"profile",name:"Two",created:clock};
        actor("bob");call("/auth/register","POST",{name:"Bob"});
        check(previous.id===String(taken+2),"skip all known peer IDs before previewing a write");
        actor(owner);call("/auth/register","POST",{name:"Alice"});
        var i;
        for(i=0;i<9;i++)images.push({kind:"image",dataBase64:"Y292ZXI="});
        var gallery=call("/posts","POST",{layout:"grid9",text:"海岸\n正文",attachments:images});
        check(gallery.attachments.length===9 && previous.extraWrites["gallery/"+gallery.id+"/8"],"nine slots");
        var article=call("/posts","POST",{kind:"long",text:"甲\n乙",layout:"grid6",articleTitle:"海风",articleLead:"沿海小记",
            mediaParagraphs:[0,1],attachments:[images[0],{kind:"video",dataBase64:"dmlkZW8="},images[1]]});
        var route="/posts/"+article.id;
        actor("bob");
        var replay=call(route);
        check(replay.layout==="stack" && replay.attachments[1].kind==="video","long form");
        check(replay.mediaParagraphs.join(",")==="0,1","inline anchors");
        call(replay.attachments[1].path.slice(3));
        check(previous.mediaId===article.id,"media grant");
        var ranks=call("/trends");
        check(!ranks.longPosts.length && !ranks.shortPosts.length,"new posts wait for the next window");
        clock+=600000;
        ranks=call("/trends");
        check(ranks.longPosts[0].title==="海风" && ranks.longPosts[0].coverPath===article.imagePath,"article board");
        check(ranks.shortPosts[0].title==="海岸","short board");
        call(route+"/reaction","PUT",{value:1});
        check(call("/trends").longPosts[0].score===2,"snapshot should be stable");
        clock+=600000;
        check(call("/trends").longPosts[0].score===8,"next tick includes votes");
        actor(owner);
        var changed=call("/posts/"+gallery.id,"PATCH",{text:"更新",version:1,layout:"horizontal",
            attachments:[{id:gallery.attachments[8].id},{id:gallery.attachments[0].id}]});
        check(changed.layout==="horizontal" && changed.attachments[0].path===gallery.attachments[8].path,"reorder");
        var revised=call(route,"PATCH",{version:1,text:"更新正文",articleTitle:"新封面",articleLead:"新前文",
            attachments:[images[0],{id:article.attachments[1].id}],mediaParagraphs:[1]});
        actor("bob");
        ranks=call("/trends");
        check(ranks.longPosts[0].title==="新封面" && ranks.longPosts[0].coverPath===revised.imagePath &&
              ranks.longPosts[0].score===8 && ranks.shortPosts[0].title==="更新" &&
              boards(ranks).indexOf(article.imagePath)<0 && boards(ranks).indexOf("海风")<0,"no obsolete labels or covers");
        windows();restrictions();
        return "PASS galleries, inline media, ranking windows, clock skew, late delivery, edits and visibility";
    } finally {Date.now=originalClock;Math.random=originalRandom;}
}());
