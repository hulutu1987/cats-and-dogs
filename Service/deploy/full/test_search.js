// ES5 fixtures for the same Firebase projection embedded in both clients.
// No files, external services, access tokens, or real user data are needed.
(function() {
    "use strict";
    function check(ok,message){if(!ok)throw new Error(message);}
    function same(a,b,message){check(JSON.stringify(a)===JSON.stringify(b),message);}
    function matches(word,text){return cdFeatures.postSearch(word)({text:text});}
    function copy(o){return JSON.parse(JSON.stringify(o));}
    function topics(list){return list.map(function(t){return t.topic;});}
    function url(text){return encodeURIComponent(text);}

    check(matches("＃ＣＡＴ　小狗","小狗散步 #Cat#"),"NFKC, case and word order");
    check(matches("CAFÉ","cafe\u0301"),"composed and decomposed");
    check(matches("小猫","小小的猫") && matches("小猫","小 小 只 猫"),"two skipped characters");
    check(!matches("小猫","小巧漂亮猫"),"third skipped character");
    check(matches("小猫狗","小黑猫和狗") && !matches("小猫狗","小黑猫和白狗"),"two gaps total");
    check(matches("🐱狗","小🐱和🐾狗") && !matches("🐱狗","🐱小小🐾狗"),"count emoji once");
    check(!matches("🐱🐾","🐾") && !matches("小猫咪","小熊咪"),"no short word edits");
    check(matches("kitten","kiten") && matches("kitten","kittan") && matches("kitten","kittien"),"one edit");
    check(matches("海岸猫咪","彼岸猫咪") && matches("海岸猫咪","海岸猫"),"edge typo");
    check(!matches("kitten","kaxton") && !matches("海岸猫咪","海边猫儿呀"),"multiple typos");
    check(!matches("＃ #","正文") && !matches(".*","正文"),"empty and literal search");
    check(matches("c++","C++ 教程"),"literal special characters");
    check(!cdFeatures.postSearch("小猫")({text:"小",authorName:"猫"}),"field boundary");

    var boundary=1800000000000, serial=1000000000000000, journal={}, stamp=boundary-100000;
    function put(uid,op,fields,when){
        var id=String(++serial),e=fields||{};
        e.uid=uid;e.op=op;e.created=when||stamp++;
        journal[id]=e;return id;
    }
    function actor(uid){
        liveReset(JSON.stringify({uid:uid}));
        liveApply(JSON.stringify({path:"/",data:journal}));
    }
    function get(path,ms,status){
        var res=JSON.parse(liveRequest(JSON.stringify({path:"/v1"+path,method:"GET",serverTimeMs:ms||boundary+1})));
        check(res.status===(status||200),"status "+path);
        return res.body;
    }
    function find(query,suffix){return get("/posts?q="+url(query)+(suffix||"")).items.map(function(p){return p.id;});}
    function topic(name){return get("/posts?topic="+url(name)).items.map(function(p){return p.id;});}
    function board(ms){return get("/trends",ms);}
    function privateRows(ms){return topics(board(ms).searchSuggestions);}
    function publicRows(){
        var b=board();return [b.items,b.cats,b.dogs,b.shortPosts,b.longPosts];
    }
    actor("cold");same(privateRows(),[],"no fake suggestions");
    ["cold","reader","alice","bob","kai","lee","bo"].forEach(function(u){put(u,"profile",{name:u});});
    var hot=put("alice","post",{text:"#露营# 今晚看星星"});
    var fav=put("bob","post",{text:"#河畔# 小花猫和狗"});
    var article=put("bob","post",{kind:"long",text:"第一段",m0:"image",articleTitle:"#果园#",articleLead:"雨后的树叶"});
    var share=put("kai","repost",{target:article,text:"#小镇# 品尝甜橙"});
    var other=put("lee","post",{text:"#露营车# 明天去山丘"});
    ["reader","bob","lee","bo"].forEach(function(uid){put(uid,"vote",{target:hot,value:1});});
    put("reader","vote",{target:hot,value:0});
    put("reader","view",{target:fav});
    put("reader","view",{target:fav});
    put("reader","view",{target:fav});
    actor("cold");
    var ranked=publicRows();
    check(ranked[0][0].topic==="露营","real heat wins on public board");
    same(privateRows(),topics(ranked[0]),"cold user follows public rank");
    same(find("树叶 boB 果园"),[share,article],"article title, lead, original author on repost");
    same(find("＃小镇 甜橙"),[share],"repost commentary");
    same(find("星星 #露营#"),[hot],"all query terms required");
    same(find("河畔 小猫"),[fav],"subsequence within body");
    same(find("#"),[],"hash alone cannot reveal feed");
    get("/posts?q="+new Array(122).join("z"),0,400);
    var first=get("/posts?q=bob&limit=1");
    check(first.items[0].id===share && first.nextCursor===share,"newest matching post first");
    same(find("bob","&limit=1&cursor="+first.nextCursor),[article],"cursor after filtering");
    same(topic("＃露营＃"),[hot],"no partial topic matches");
    same(topic("果园"),[share,article],"root topic on repost");
    same(topic("小镇"),[share],"repost topic only");
    actor("reader");
    same(publicRows(),ranked,"reader's public order unchanged");
    check(privateRows()[0]==="河畔","a reader without likes still receives relevant suggestions");
    put("reader","vote",{target:other,value:-1},boundary);
    actor("reader");
    check(privateRows()[0]==="河畔","boundary event excluded");
    check(privateRows(boundary+600000)[0]==="露营车","dog vote affects next window");
    put("reader","block",{target:"bob",value:1},boundary+25);
    actor("reader");
    same(find("树叶"),[],"blocked original and repost hidden");
    same(topic("小镇"),[],"blocked repost tag hidden");
    check(!/河畔|果园|小镇/.test(privateRows().join(",")),"block revokes previously suggested subjects now");
    put("reader","block",{target:"bob",value:0},boundary+30);
    put("bob","edit",{target:fav,text:"#溪流#",version:1},boundary+40);
    actor("reader");
    check(!/河畔|溪流/.test(privateRows().join(",")),"remove retired topics, do not anticipate replacements");

    // Isolate interaction weights from the API and events, including hidden
    // content and a repeated tag in two different posts.
    var fixture={me:"me",posts:{},views:{},votes:{},comments:{},follows:{me:{author4:true}}};
    function add(i,name){
        fixture.posts[i]={id:String(i),authorId:"author"+i,text:"#"+name+"#",createdAt:boundary/1000-200+i};
    }
    ["猫","狗","评论","自发","关注","浏览","浏览","热门","其他","更多","私密","待审核"].forEach(function(n,i){add(i,n);});
    fixture.votes={0:{me:1},1:{me:-1},7:{a:1,b:1,c:1},10:{me:1},11:{me:1}};
    fixture.views={2:{me:true},5:{me:true},6:{me:true}};
    fixture.comments={c:{postId:"2",authorId:"me"},d:{postId:"2",authorId:"me"}};
    fixture.posts[3].authorId="me";
    fixture.posts[10].visibility="private";fixture.posts[11].moderationStatus="pending";
    var result=liveTrends(fixture,boundary/1000);
    var picks=topics(result.searchSuggestions);
    check(picks.length===8 && result.items[0].topic==="热门","bounded suggestions separate from heat");
    same(picks.slice(0,6),["狗","猫","浏览","评论","自发","关注"],"per-post max, across-post sum and stable ties");
    check(!/私密|待审核/.test(JSON.stringify(result.searchSuggestions)),"no private or unreviewed topics");
    result.searchSuggestions.forEach(function(t){
        var original=result.items.filter(function(r){return r.topic===t.topic;})[0];
        same(t,original,"preserve score and published counts");
        same(Object.keys(t).sort(),["catLikes","dogLikes","postCount","score","topic"],"do not expose personal signals");
    });
    var otherViewer=copy(fixture);otherViewer.me="stranger";
    var cold=liveTrends(otherViewer,boundary/1000);
    same(cold.searchSuggestions,cold.items.slice(0,8),"no cross-account signal leakage");
    return "PASS fuzzy post search, precise topic routes, scoped suggestions, privacy and UTC boundaries";
}());
