// Local projections of visible social data. ES5 for JavaScriptCore and Rhino.
var cdFeatures = (function () {
    "use strict";
    var day = 86400;
    function map() { return Object.create(null); }
    function field(o,k) { return o && Object.prototype.hasOwnProperty.call(o,k) ? o[k] : null; }
    function index(o,k) { return field(o,k) || map(); }
    function each(o,fn) { var k; for(k in (o || {})) if(Object.prototype.hasOwnProperty.call(o,k)) fn(o[k],k); }
    function edge(o,a,b) { return field(field(o,a),b); }
    function clock(s) { return Math.floor(typeof s.nowSeconds === "number" ? s.nowSeconds : Date.now()/1000); }
    function blocked(s,a,b) {
        return !!(field(s.suspensions,a) || field(s.suspensions,b) || edge(s.blocks,a,b) || edge(s.blocks,b,a));
    }
    function scope(s,subject) {
        var posts=map(), comments=map(), seen=map();
        function actor(a) { return a && !blocked(s,s.me,a) && !blocked(s,subject,a); }
        function published(p) {
            return p && actor(p.authorId) && !p.deleted && (!p.moderationStatus || p.moderationStatus==="published");
        }
        function eligible(p) {return published(p) && (!p.visibility || p.visibility==="public");}
        each(s.posts,function(p,k){
            if(!eligible(p)) return;
            var root=p.originalId ? field(s.posts,p.originalId) : p;
            if(!eligible(root) || root.originalId) return;
            posts[k]={post:p, root:root, source:String(p.originalId || k)};
        });
        // Iterate parent links without recursion. A missing, private or cyclic ancestor hides its replies.
        each(s.comments,function(c,k){
            if(!published(c) || !posts[c.postId]) return;
            var cur=c, key=k;
            while(cur.parentId) {
                key=cur.parentId;
                if(seen[key]===k) return;
                seen[key]=k;
                cur=field(s.comments,key);
                if(!published(cur) || cur.postId!==c.postId) return;
            }
            comments[k]=c;
        });
        function eligibleActor(p,a) {
            return actor(a) && a!==p.post.authorId && a!==p.root.authorId &&
                !blocked(s,a,p.post.authorId) && !blocked(s,a,p.root.authorId);
        }
        return {posts:posts, comments:comments, actor:actor, external:eligibleActor};
    }
    function metrics(s,uid,visible) {
        var today=Math.floor(clock(s)/day), points=map(), activity=map(), scoreKeys=map();
        var n=0,cats=0,total=0,reposts=0,latest=null,records=0,score=0;
        function when(ts){return typeof ts==="number" ? Math.floor(ts/day) : today;}
        function valid(d){return d>=today-29 && d<=today;}
        function sample(kind,id,d,cat){
            var key=JSON.stringify([kind,id,d]);
            if(!activity[key]){activity[key]=true;n++;if(cat)cats++;}
        }
        function record(p,id,who,d,kind,v){
            if(!valid(d) || !visible.external(p,who))return;
            if(who===uid) sample(kind,kind==="vote"?id:p.source,kind==="vote"?null:d,kind==="view"||v===1);
            if(who!==uid && p.post.authorId!==uid)return;
            var key=JSON.stringify([id,who,kind,d]);
            if(scoreKeys[key])return;
            scoreKeys[key]=true;records++;
            points[d]=(points[d] || 0)+((kind==="comment" || (kind==="vote" && who!==uid))?2:1);
        }
        each(visible.posts,function(p,id){
            var post=p.post,t=+post.createdAt||0;
            if(post.authorId===uid){
                total++;if(post.originalId)reposts++;
                if(latest===null || latest<t)latest=t;
                if(valid(when(t)) && (!post.originalId || p.root.authorId!==uid))
                    sample("publish",p.source,null,!post.originalId);
            }
            each(field(s.votes,id),function(v,a){
                if(v===1 || v===-1)record(p,id,a,when(edge(s.voteTimes,id,a)),"vote",v);
            });
            each(field(s.views,id),function(v,a){
                if(!v)return;
                var days=edge(s.viewDays,id,a);
                if(days && typeof days==="object")each(days,function(on,d){if(on)record(p,id,a,+d,"view",0);});
                else record(p,id,a,when(edge(s.viewTimes,id,a)),"view",0);
            });
        });
        each(visible.comments,function(c,id){
            record(visible.posts[c.postId],c.postId,c.authorId,when(c.createdAt),"comment",0);
            var v=edge(s.votes,id,uid);
            if((v===1||v===-1) && uid!==c.authorId && valid(when(edge(s.voteTimes,id,uid))))
                sample("commentVote",id,null,v===1);
        });
        each(points,function(x){score+=Math.min(10,x);});
        var cat=n ? Math.floor((200*cats+n)/(2*n)) : 50;
        return {
            publication:{postCount:total,originalCount:total-reposts,repostCount:reposts,lastPublishedAt:latest},
            affinity:{cat:cat,dog:100-cat,samples:n,camp:n<3?"exploring":cat>55?"cat":cat<45?"dog":"balanced"},
            score:{value:records?Math.min(100,score):null,maximum:100,sampleCount:records,
                description:"近 30 个 UTC 自然日的公开互动。有效阅读或被阅读各 1 分。猫猫赞和狗狗赞同分，给贴文点赞 1 分，收到贴文赞 2 分。参与或收到评论 2 分。阅读和评论按人、帖、日去重。每天最多 10 分，总分最多 100。"}
        };
    }
    function person(s,uid){
        uid=String(uid);
        if(blocked(s,s.me,uid))return null;
        var profile=index(s.people,uid), visible=scope(s,uid), result=metrics(s,uid,visible);
        var obj={id:uid,name:profile.name || "",bio:profile.bio || "",city:profile.city||"",website:profile.website||"",followingCount:0,followerCount:0,
            isFollowing:!!edge(s.follows,s.me,uid),followsMe:!!edge(s.follows,uid,s.me),
            publication:result.publication,score:result.score,revision:s.revision||0};
        if(profile.avatar)obj.avatar=profile.avatar;
        each(field(s.follows,uid),function(on,id){if(on && id!==uid && visible.actor(id))obj.followingCount++;});
        each(s.follows,function(row,id){if(field(row,uid) && id!==uid && visible.actor(id))obj.followerCount++;});
        if(uid===s.me){
            obj.email=s.email||"";
            obj.profileLink=s.profileLink||null;obj.petAffinity=result.affinity;
        }
        return obj;
    }
    function normalize(text){
        return String(text || "").replace(/[！-～]/g,function(c){return String.fromCharCode(c.charCodeAt(0)-65248);}).replace(/　/g," ");
    }
    // Compile query words once per read. No part of a search becomes a
    // regular expression. Walk Unicode code points even on ES5 engines.
    function normalizedSearch(text){
        return (text.normalize?text.normalize("NFKC"):normalize(text)).toLowerCase().replace(/#/g,"");
    }
    function width(text,at){
        var first=text.charCodeAt(at),second=text.charCodeAt(at+1);
        return first>=0xD800 && first<=0xDBFF && second>=0xDC00 && second<=0xDFFF ? 2 : 1;
    }
    function wordMatcher(word){
        var points=word.match(/[\uD800-\uDBFF][\uDC00-\uDFFF]|[\s\S]/g);
        var first=points[0],last=points[points.length-1],typos=points.length>=4;
        var prefix=word.slice(0,-last.length),suffix=word.slice(first.length);
        return function(text){
            if(text.indexOf(word)>=0)return true;
            if(points.length<2 || text.length<points.length-(typos?1:0))return false;
            // Dropping an edge character also covers a substitution there.
            if(typos && (text.indexOf(suffix)>=0 || text.indexOf(prefix)>=0))return true;
            if(text.indexOf(last)<0)return false;
            var start,offset,skips,i,j,n,rest;
            for(start=text.indexOf(first);start>=0;start=text.indexOf(first,start+first.length)){
                offset=start+first.length; skips=0; i=first.length;
                while(i<word.length){
                    j=width(word,i);
                    if(text.substr(offset,j)===word.substr(i,j)){
                        i+=j; offset+=j; continue;
                    }
                    n=width(text,offset);
                    if(typos && !skips){
                        // At the first mismatch, either remove one query point
                        // or replace it. Extra text points are covered below.
                        rest=word.slice(i+j);
                        if(text.substr(offset,rest.length)===rest ||
                           text.substr(offset+n,rest.length)===rest)return true;
                    }
                    if(offset>=text.length || ++skips>2)break;
                    offset+=n;
                }
                if(i===word.length)return true;
            }
            return false;
        };
    }
    function postSearch(query){
        var words=normalizedSearch(query).match(/\S+/g)||[], seen=map();
        var matches=words.filter(function(word){
            if(seen[word])return false;
            seen[word]=true;
            return true;
        }).sort(function(a,b){return b.length-a.length;}).map(wordMatcher);
        return function(post){
            if(!matches.length)return false;
            var fields=[post.articleTitle,post.articleLead,post.text,post.commentary,
                post.authorName,post.originalAuthorName].filter(Boolean).map(function(value){
                    return normalizedSearch(value).replace(/\s/g,"");
                });
            // Different words may come from different fields. Never form a
            // single word across the boundary between an author and a body.
            return matches.every(function(match){return fields.some(match);});
        };
    }
    function topicKey(value){
        return normalize(value).toLowerCase().trim().replace(/^#+|#+$/g,"").trim();
    }
    function tags(text){
        var x=normalize(text), hits=[], result=map(), i, m, intro;
        var letters="A-Za-z0-9_À-ÖØ-öø-ʯͰ-ԯא-תء-غف-ي٠-٩پ-یअ-हก-๙ぁ-ヿ㐀-鿿가-힣";
        var word="["+letters+"]["+letters+"-]*";
        var pair=new RegExp("#("+word+"(?:[ \\t]+"+word+")*)#","g");
        var single=new RegExp("#("+word+")","g");
        var rest=x.replace(pair,function(all,name,pos){hits.push([pos,name]);return new Array(all.length+1).join(" ");});
        while((m=single.exec(rest))!==null)hits.push([m.index,m[1]]);
        if(!hits.length){
            intro=x.trim().split(/[\n。！？，、；：.!?,;:]/)[0].replace(/^[\s#“”‘’"'《》]+|[\s#“”‘’"'《》]+$/g,"");
            if(intro.split(/\s+/).length>5)intro=intro.split(/\s+/).slice(0,5).join(" ");
            intro=intro.slice(0,24).replace(/[\uD800-\uDBFF]$/,"").trim();
            if(intro.length>=2 && new RegExp("["+letters.replace("_","")+"]").test(intro))hits.push([0,intro]);
        }
        hits.sort(function(a,b){return a[0]-b[0];});
        for(i=0;i<Math.min(hits.length,12);i++){
            var name=hits[i][1].slice(0,40), key=name.toLowerCase();
            if(!result[key])result[key]=name;
        }
        return result;
    }
    function topics(p){
        var names=tags([p.root.articleTitle,p.root.articleLead,p.root.text].join("\n"));
        if(p.post.originalId)each(tags(p.post.commentary),function(v,k){if(!names[k] || v<names[k])names[k]=v;});
        return names;
    }
    // s contains only committed history before the UTC boundary. Never use
    // current activity for scores, even on the first read or a cold restart.
    function trends(s,now,current){
        now=Math.floor(typeof now==="number"?now:clock(s));
        current=current||s;
        var start=Math.floor(now/600)*600, visible=scope(s,s.me);
        var latest=current===s?visible:scope(current,current.me);
        var grouped=map(), commentActors=map();
        var lists={items:[],cats:[],dogs:[],shortPosts:[],longPosts:[]};
        each(visible.comments,function(c,id){
            if(!latest.comments[id])return;
            if(!commentActors[c.postId])commentActors[c.postId]=map();
            commentActors[c.postId][c.authorId]=true;
        });
        each(visible.posts,function(p,id){
            var live=latest.posts[id], time=+p.post.createdAt || 0;
            if(!live || live.source!==p.source || time<start-604800 || time>=start)return;
            // Titles, thumbnails and identities must still be public and match
            // the edition opened by tapping. Retire old tags immediately and
            // defer new topics (including on a repost) to the next window.
            var post=live.post, names=topics(p);
            if(p.root.version!==live.root.version || p.root.text!==live.root.text ||
               p.root.articleTitle!==live.root.articleTitle || p.root.articleLead!==live.root.articleLead ||
               p.post.commentary!==post.commentary){
                var updated=topics(live);
                each(names,function(name,key){if(updated[key])names[key]=updated[key];else delete names[key];});
            }
            var participants=map(),cats=0,dogs=0,score=0;
            // The strongest signal counts once per post, using exactly the
            // same access checks and time boundary as the public board.
            var interest=edge(s.follows,s.me,post.authorId)?2:0;
            function add(actor,points,vote,personal){
                if(points!==2 && (!visible.external(p,actor) || !latest.external(live,actor)))return;
                if(actor===s.me)interest=Math.max(interest,personal);
                var a=participants[actor] || (participants[actor]={points:0});
                a.points=Math.max(points,a.points);
                if(vote===1){a.cat=true;cats++;}
                if(vote===-1){a.dog=true;dogs++;}
            }
            add(post.authorId,2,0,3);
            each(field(s.votes,id),function(v,a){if(v===1 || v===-1)add(a,6,v,5);});
            each(commentActors[id],function(v,a){add(a,3,0,4);});
            each(field(s.views,id),function(v,a){if(v)add(a,1,0,2);});
            each(names,function(name,key){
                var g=grouped[key] || (grouped[key]={topic:name,count:0,latest:time,participants:map(),cats:0,dogs:0,interest:0});
                g.interest+=interest;
                g.count++;if(name<g.topic)g.topic=name;g.latest=Math.max(g.latest,time);
                g.cats+=cats;g.dogs+=dogs;
                each(participants,function(a,actor){
                    var prior=g.participants[actor] || (g.participants[actor]={points:0});
                    prior.points=Math.max(a.points,prior.points);
                    if(a.cat)prior.cat=true;
                    if(a.dog)prior.dog=true;
                });
            });
            if(post.originalId)return;
            each(participants,function(a){score+=a.points;});
            var article=post.kind==="long", first=(post.attachments||[])[0]||{};
            var intro=(post.text||"").trim().split("\n",1)[0].trim();
            var chars=intro.match(/[\uD800-\uDBFF][\uDC00-\uDFFF]|[\s\S]/g)||[];
            if(chars.length>32)intro=chars.slice(0,32).join("").trim()+"…";
            var row={postId:id,authorName:post.authorName || (field(current.people,post.authorId)||{}).name || "",
                title:post.articleTitle || intro || (first.kind==="video"?"视频动态":"图片动态"),
                score:score,catLikes:cats,dogLikes:dogs};
            if(article)row.coverPath=first.kind==="image"?(first.thumbnailPath||first.path):post.imagePath;
            lists[article?"longPosts":"shortPosts"].push({key:id,time:time,heat:score,row:row});
        });
        each(grouped,function(g,key){
            var heat=0,c=0,d=0;
            each(g.participants,function(p){heat+=p.points;if(p.cat)c++;if(p.dog)d++;});
            function put(board,score){
                lists[board].push({key:key,time:g.latest,heat:heat,row:{topic:g.topic,postCount:g.count,score:score,catLikes:g.cats,dogLikes:g.dogs}});
            }
            put("items",heat);
            if(c)put("cats",6*c+Math.floor(4*c*c/(c+d)));
            if(d)put("dogs",6*d+Math.floor(4*d*d/(c+d)));
        });
        each(lists,function(rows,key){
            rows.sort(function(a,b){return b.row.score-a.row.score || b.heat-a.heat || b.time-a.time || (a.row.postId ? compareEventIds(b.key,a.key) : (a.key<b.key?-1:a.key>b.key?1:0));});
            lists[key]=rows.slice(0,30).map(function(a){return a.row;});
        });
        // Keep public heat intact, including tie order on older engines.
        // Never serialize private weights or change any of the five boards.
        lists.searchSuggestions=lists.items.map(function(row,i){
            return {row:row,rank:i,interest:grouped[row.topic.toLowerCase()].interest};
        }).sort(function(a,b){
            return b.interest-a.interest || a.rank-b.rank;
        }).slice(0,8).map(function(entry){return entry.row;});
        lists.updatedAt=start;lists.serverTime=now;lists.nextRefreshAt=start+600;
        lists.trendAccess=current.trendAccess||"";
        return lists;
    }
    return {scope:scope,blocked:blocked,trends:trends,person:person,
        affinity:function(s,uid){return metrics(s,uid,scope(s,uid)).affinity;},
        postSearch:postSearch,topicKey:topicKey,topics:topics,tags:tags};
}());
// Firebase room IDs are decimal strings. Two 16-digit IDs can round to
// the same JS number, so compare them exactly on equal commit timestamps.
function compareEventIds(a,b){return a.length-b.length || (a<b?-1:a>b?1:0);}
function liveTrends(s,nowSeconds,current){return cdFeatures.trends(s,nowSeconds,current);}
function livePerson(s,uid){return cdFeatures.person(s,String(uid));}
function liveAffinity(s,uid){return cdFeatures.affinity(s,String(uid));}
// Small, invitation-only Firebase test room. Data is an immutable public event
// journal, never a place for private posts, credentials, or billing records.
var liveRoom = (function () {
    "use strict";
    var user, events, state, lastId = 0, sampledBefore = 0, corrections = 0;
    function table() { return Object.create(null); }
    function row(t,id) { return t[id] || (t[id] = table()); }
    function values(t) { return Object.keys(t).map(function(k) { return t[k]; }); }
    function merge(a,b) { Object.keys(b).forEach(function(k){a[k]=b[k];});return a; }
    function status(s) { return {revision:s.revision,trendAccess:s.trendAccess}; }
    function reset(input) {
        user=JSON.parse(input); events=table(); sampledBefore=corrections=0; state=project(events);
        return "{}";
    }
    // Keep the event stream scalar. Only the owner may retain an attachment by
    // slot from this exact preceding edition. A new file has its own immutable URL.
    function applyEdition(item,e,id) {
        var next=[], used=table(), positions=[], i,slot,part,prior,paragraph,end=(e.text||"").split("\n").length;
        if(e.m0 || e.clearMedia){
            for(i=0;i<9 && e["m"+i];i++){
                slot=e["m"+i];
                if(slot==="image" || slot==="video"){
                    var path="/v1/media/"+id+"/items/"+i;
                    part={id:id+"_"+i,kind:slot,path:path};
                    if(slot==="image")part.thumbnailPath=path;
                } else if(/^keep[0-8]$/.test(slot) && !used[slot]){
                    prior=Number(slot.charAt(4));
                    part=item.attachments[prior];
                    if(!part)return false;
                    used[slot]=true;
                } else return false;
                next.push(part);
            }
        } else next=item.attachments;
        if(item.kind==="long" && e.articleTitle){
            if(!e.articleLead || !next.length || next[0].kind!=="image" || !(e.text||"").trim())return false;
            for(i=1;i<next.length;i++){
                paragraph=e["p"+i];
                if(typeof paragraph!=="number" || paragraph%1 || paragraph<0 || paragraph>end)return false;
                positions.push(paragraph);
            }
            item.articleTitle=e.articleTitle;item.articleLead=e.articleLead;item.mediaParagraphs=positions;
        }
        item.attachments=next;
        item.imagePath=next.length && next[0].kind==="image"?next[0].path:undefined;
        item.videoPath=next.length && next[0].kind==="video"?next[0].path:undefined;
        item.thumbnailPath=next.length?next[0].thumbnailPath:undefined;
        item.layout=item.kind==="long"?"stack":(e.layout||item.layout);
        item.placement=item.kind==="long"?"after":(e.placement||item.placement);
        return true;
    }
    function committed(ms) {
        return typeof ms==="number" && ms>0 && ms<=8640000000000000 && ms%1===0;
    }
    function project(log,rankingView) {
        // Only the latest vote per actor and target owns a notification.
        var voteNotices=table();
        var s={blocks:table(),names:table(),usage:[],me:user.uid,email:user.email,people:table(),posts:table(),comments:table(),
            votes:table(),voteTimes:table(),views:table(),viewTimes:table(),myReadDays:table(),follows:table(),
            notices:table(),requests:table(),media:table(),editions:table(),revision:0,
            trendAccess:"00000000000000000000000000000000"};
        // Sort on the Firebase timestamp, not the clock used to form the random ID.
        var ordered=Object.keys(log).filter(function(k){return committed(log[k].created);});
        ordered.sort(function(a,b){return log[a].created-log[b].created || compareEventIds(a,b);});
        ordered.forEach(function(id) {
            var e=log[id], u=e.uid, time=e.created/1000, t=e.target, p=s.posts[t], c=s.comments[t], who=s.people[u];
            if (!u || !isFinite(time)) return;
            s.revision++;
            if (e.requestId) {
                var key=u+"/"+e.op+"/"+e.requestId;
                if (s.requests[key]) return;
                s.requests[key]=id;
            }
            function notice(owner,kind,post,comment) {
                if(owner===s.me && u!==s.me) s.notices[id]={id:id,actor:u,kind:kind,postId:post,commentId:comment,
                    createdAt:time,read:false};
            }
            if(e.op==="profile"){
                if(who) s.trendAccess=id+id;
                if(who)delete s.names[who.name.toLowerCase()];
                s.names[e.name.toLowerCase()]=u;
                s.people[u]={id:u,name:e.name,bio:e.bio||"",city:e.city||"",website:e.website||""};
                // Old clients have no avatar field. A later profile edit from
                // one of those clients must not clear the current portrait.
                var portrait=e.avatar===undefined ? who && who.avatar : e.avatar;
                if(portrait)s.people[u].avatar=portrait;
                return;
            }
            if (!who) return;
            if(e.op==="block"){
                if(e.value){
                    row(s.blocks,u)[t]=true;
                    delete row(s.follows,u)[t]; delete row(s.follows,t)[u];
                } else delete row(s.blocks,u)[t];
                s.trendAccess=id+id;
                return;
            }
            // Count publication events before visibility filtering. Hiding an
            // author or the original of a repost can never refund a slot.
            if(u===s.me && (e.op==="post" || e.op==="repost"))
                s.usage.push({time:time,kind:e.kind||"standard",slot:e.slot});
            if(e.op==="post" || (e.op==="repost" && p)){
                var item={id:id,authorId:u,text:e.text||"",visibility:"public",createdAt:time,
                    kind:e.kind||"standard",moderationStatus:"published",version:1,layout:e.layout||"grid",
                    placement:e.placement||"after",attachments:[],commentCount:0,
                    deviceModel:e.deviceModel,locationCity:e.locationCity};
                if(e.blob==="image" || (e.imageRef && log[e.imageRef] && log[e.imageRef].blob==="image")) {
                    // A post has its own identity. Reuse only an immutable, approved
                    // original's media URL, so a warm viewer can reuse its bitmap.
                    var mediaId=e.imageRef||id, path="/v1/media/"+mediaId;
                    s.media[path]=mediaId;
                    item.imagePath=path; item.thumbnailPath=path;
                    item.attachments.push({id:id,kind:"image",path:path,thumbnailPath:path});
                }
                if(e.op==="repost"){
                    item.originalId=p.originalId||t;
                    item.commentary=e.text||"";
                    notice(s.posts[item.originalId].authorId,"repost",item.originalId);
                }
                if(applyEdition(item,e,id)){s.posts[id]=item;s.editions[id]=id;}
            } else if(e.op==="edit" && p && !p.originalId && p.authorId===u && e.version===p.version){
                if(!applyEdition(p,e,id))return;
                s.editions[t]=id; p.text=e.text||""; p.version++; s.trendAccess=id+id;
            } else if(e.op==="comment" && p){
                var parent=s.comments[e.parentId];
                var comment={id:id,postId:t,authorId:u,text:e.text||"",createdAt:time,moderationStatus:"published"};
                if(parent && parent.postId===t) comment.parentId=e.parentId;
                if(e.blob==="audio") {
                    comment.audioPath="/v1/media/"+t+"/audio/"+id;
                    s.media[comment.audioPath]=id;
                }
                s.comments[id]=comment; p.commentCount++;
                notice(p.authorId,"comment",t,id);
                if(comment.parentId && parent.authorId!==p.authorId) notice(parent.authorId,"reply",t,id);
            } else if(e.op==="follow"){
                if(e.value) row(s.follows,u)[t]=true; else delete row(s.follows,u)[t];
            } else if(e.op==="view" && p && p.authorId!==u){
                row(s.views,t)[u]=true; row(s.viewTimes,t)[u]=time;
                // Keep day receipts only for this viewer. Re-reading on a later day
                // must not increase the public count of distinct readers.
                if(u===s.me && !rankingView)row(s.myReadDays,t)[Math.floor(time/86400)]=true;
            } else if(e.op==="vote" && (p||c)){
                if(e.value) row(s.votes,t)[u]=e.value; else delete row(s.votes,t)[u];
                row(s.voteTimes,t)[u]=time;
                var priorVote=row(voteNotices,u);
                if(priorVote[t]) delete s.notices[priorVote[t]];
                delete priorVote[t];
                if(e.value && (p||c).authorId===s.me && u!==s.me){
                    priorVote[t]=id;
                    notice(s.me,e.value===1?"like":"dislike",p?t:c.postId,c?t:undefined);
                }
            } else if(e.op==="read" && s.notices[t]) s.notices[t].read=true;
        });
        if(rankingView){
            // Recheck today's access before any filtering, in both directions.
            // This also restores a previously hidden entry on unblock.
            s.blocks=rankingView.blocks;s.suspensions=rankingView.suspensions;
            return s;
        }
        // Preserve the journal. Rebuild only the signed-in viewer's projection,
        // including reply ancestors, repost roots, notices and attachment grants.
        var visible=cdFeatures.scope(s,s.me);
        Object.keys(s.posts).forEach(function(k){
            if(!visible.posts[k])delete s.posts[k]; else s.posts[k].commentCount=0;
        });
        Object.keys(s.comments).forEach(function(k){
            var c=s.comments[k];
            if(!visible.comments[k])delete s.comments[k];else s.posts[c.postId].commentCount++;
        });
        s.media=table();
        values(s.posts).forEach(function(x){
            x.attachments.forEach(function(part){
                s.media[part.path]=part.path.split("/")[3];
            });
        });
        values(s.comments).forEach(function(x){if(x.audioPath)s.media[x.audioPath]=x.id;});
        Object.keys(s.notices).forEach(function(k){
            var n=s.notices[k];
            if(!visible.actor(n.actor) || !s.posts[n.postId] || (n.commentId && !s.comments[n.commentId]))delete s.notices[k];
        });
        function decorate(x){
            x.authorName=s.people[x.authorId].name;
            if(s.people[x.authorId].avatar)x.authorAvatar=s.people[x.authorId].avatar;
            var votes=s.votes[x.id]||{};
            x.myReaction=votes[s.me]||0; x.likes=0; x.dislikes=0;
            Object.keys(votes).forEach(function(uid){if(!visible.actor(uid))return;var v=votes[uid];if(v===1)x.likes++;else if(v===-1)x.dislikes++;});
        }
        values(s.comments).forEach(decorate);
        values(s.posts).forEach(function(p){
            decorate(p);
            p.viewCount=Object.keys(s.views[p.id]||{}).filter(visible.actor).length;
            var root=s.posts[p.originalId];
            if(root) {
                p.originalAuthorId=root.authorId; p.originalAuthorName=s.people[root.authorId].name;
                if(s.people[root.authorId].avatar)p.originalAuthorAvatar=s.people[root.authorId].avatar;
                p.originalCreatedAt=root.createdAt;
                ["text","imagePath","videoPath","thumbnailPath","attachments","layout","placement","kind","articleTitle","articleLead","mediaParagraphs"].forEach(function(k){p[k]=root[k];});
            }
        });
        values(s.notices).forEach(function(n){
            var actor=s.people[n.actor];
            n.actorName=actor.name;
            if(actor.avatar)n.actorAvatar=actor.avatar;
            delete n.actor;
        });
        return s;
    }
    function rankings(serverTimeMs) {
        var calibrated=typeof serverTimeMs==="number" && committed(Math.floor(serverTimeMs));
        var now=calibrated?Math.floor(serverTimeMs):0, log=table();
        // A receipt is a lower bound when native clock calibration is missing.
        // A fast device clock must never admit this window's writes early.
        if(!calibrated)Object.keys(events).forEach(function(k){
            var t=events[k].created;
            if(committed(t))now=Math.max(now,t);
        });
        if(!now)now=Date.now(); // no committed events, hence empty lists
        var cutoff=Math.floor(now/600000)*600000;
        Object.keys(events).forEach(function(k){
            var e=events[k];
            if(committed(e.created) && e.created<cutoff)log[k]=e;
        });
        // Replay before collapsing votes. A later switch or cancellation must
        // not erase the choice that was in effect at the boundary.
        var out=liveTrends(project(log,state),Math.floor(now/1000),state);
        sampledBefore=cutoff;
        out.clockSource=calibrated?"server":"fallback";
        if(!calibrated)out.nextRefreshAt=out.serverTime+3;
        return out;
    }
    function apply(input) {
        var event=JSON.parse(input),key=event.path.slice(1),before=events,repair=false;
        function changed(id,incoming){
            // A write receipt and its SSE echo may use a different key order.
            var prior=before[id];
            if(prior && incoming && Object.keys(prior).length===Object.keys(incoming).length &&
               Object.keys(incoming).every(function(k){return prior[k]===incoming[k];}))return false;
            // An authoritative replacement/removal or a late delivery from
            // before the sampled boundary must invalidate the native display.
            if((prior && committed(prior.created)) ||
               (incoming && committed(incoming.created) && incoming.created<sampledBefore))repair=true;
            return true;
        }
        if(key===""){
            var change=event.data||{};
            if(!event.patch){
                repair=Object.keys(before).some(function(id){return !change[id] && committed(before[id].created);});
                events=table();
            }
            Object.keys(change).forEach(function(id){
                changed(id,change[id]);
                if(change[id])events[id]=change[id];else delete events[id];
            });
        } else {
            if(!changed(key,event.data))return JSON.stringify(status(state));
            if(event.data)events[key]=event.data;else delete events[key];
        }
        state=project(events);
        // Keep the opaque 32-hex access token used by both native caches.
        // Ordinary new interactions never trigger a ranking refresh.
        if(repair)corrections++;
        if(corrections)state.trendAccess=state.trendAccess.slice(0,16)+("0000000000000000"+corrections.toString(16)).slice(-16);
        return JSON.stringify(status(state));
    }
    function fail(message,code,error) { throw {status:code||400,body:{message:message,error:error||"unsupported_in_test"}}; }
    function required(x){if(!x)fail("内容不存在或已不可见。",404,"unavailable");return x;}
    function queryOf(path) {
        var q=table();
        (path.split("?")[1]||"").split("&").forEach(function(kv){
            var i=kv.indexOf("=");
            if(i>0)q[kv.slice(0,i)]=decodeURIComponent(kv.slice(i+1).replace(/\+/g," "));
        });
        return q;
    }
    function page(rows,q,s,ascending) {
        var limit=Math.max(1,Math.min(100,Number(q.limit)||40)), start=0;
        rows.sort(function(a,b){return ((a.createdAt||0)-(b.createdAt||0) || (a.id<b.id?-1:a.id>b.id?1:0))*(ascending?1:-1);});
        if(q.cursor) rows.some(function(r,i){if(r.id!==q.cursor)return false; start=i+1;return true;});
        var items=rows.slice(start,start+limit);
        return merge({items:items,nextCursor:start+limit<rows.length?items[items.length-1].id:null},status(s));
    }
    function readDay(request) {
        return Math.floor((committed(request.serverTimeMs) ? request.serverTimeMs : Date.now())/86400000);
    }
    // "rows" is the whole already-authorized feed in descending publication order.
    // This is a private summary for the viewer, never a property of the post.
    function homeUpdates(rows,s,today) {
        var authors=table(), followed=s.follows[s.me]||table(), updates=[];
        Object.keys(s.myReadDays).forEach(function(id){
            var post=s.posts[id], counted=false;
            if(!post || post.authorId===s.me || post.originalAuthorId===s.me || followed[post.authorId])return;
            Object.keys(s.myReadDays[id]).forEach(function(day){
                if(+day<today-29 || +day>today)return;
                var score=authors[post.authorId] || (authors[post.authorId]={posts:0,first:day,returned:false});
                if(!counted){score.posts++;counted=true;}
                if(day!==score.first)score.returned=true;
            });
        });
        for(var i=0;i<rows.length && updates.length<40;i++){
            var post=rows[i], score=authors[post.authorId];
            if(post.authorId===s.me || post.visibility!=="public" || post.moderationStatus!=="published")continue;
            if(followed[post.authorId] || (score && score.returned && score.posts>=3))
                updates.push({id:post.id,authorId:post.authorId,authorName:post.authorName,
                    authorAvatar:post.authorAvatar,createdAt:post.createdAt});
        }
        return updates;
    }
    function quota(s,kind,editing) {
        if(!kind)kind="standard";
        if(kind!=="standard" && kind!=="long")fail("贴文类型无效。");
        var weekly=kind==="long",span=weekly?604800:86400,offset=weekly?259200:0;
        var start=Math.floor((Date.now()/1000+offset)/span)*span-offset;
        var slots=weekly?["w"]:["s1","s2","s3"], used=table(),legacy=0;
        s.usage.forEach(function(entry){
            if(entry.kind!==kind || entry.time<start || entry.time>=start+span)return;
            if(entry.slot)used[entry.slot]=true; else legacy++;
        });
        var open=slots.filter(function(slot){return !used[slot];}).slice(legacy);
        return {slot:open[0],info:{kind:kind,period:weekly?"week":"day",limit:slots.length,
            remaining:open.length,resetAt:start+span,allowed:!!editing || !!open.length}};
    }
    function nickname(value) {
        if(typeof value!=="string" || /[.#$\[\]\/\x00-\x1f\x7f]/.test(value))
            fail("昵称不能含 . # $ [ ] / 或控制字符。",400,"invalid_nickname");
        var name=value.trim().replace(/\s+/g," ");
        if(!name || name.length>40)fail("昵称应为 1 至 40 个字符。",400,"invalid_nickname");
        return name;
    }
    // Rhino and JavaScriptCore have no shared atob. Read just the JPEG
    // segment headers without materialising an array of individual pixels.
    function validAvatar(value) {
        if(typeof value!=="string")return false;
        if(value==="" || /^(cat|dog)_(0[1-9]|10)$/.test(value))return true;
        if(value.length<=405 || value.length>65541 || value.length%4!==1 || value.slice(0,9)!=="jpeg:/9j/")return false;
        var b=value.slice(5), chars="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        if(/[^A-Za-z0-9+\/=]/.test(b) || !/([Pfv\/]\/Z|\/2Q==|\/9k=)$/.test(b))return false;
        var size=b.length/4*3-(b.slice(-2)==="=="?2:b.slice(-1)==="="?1:0);
        if(b.slice(0,Math.floor(size*8/6)).indexOf("=")!==-1)return false;
        function byte(n) {
            var i=Math.floor(n*8/6);
            return ((chars.indexOf(b.charAt(i))<<6 | chars.indexOf(b.charAt(i+1))) >> (4-2*(n%3))) & 255;
        }
        function word(n){return byte(n)*256+byte(n+1);}
        var frame=false;
        for(var pos=2;pos+4<size-2;){
            if(byte(pos)!==255)return false;
            var marker=byte(pos+1), length=word(pos+2);
            if(length<2 || pos+2+length>=size-2)return false;
            if(marker===218)return frame && length>=6;
            if(marker===192 || marker===194){
                if(frame || length<11 || byte(pos+4)!==8 || word(pos+5)!==256 || word(pos+7)!==256)return false;
                frame=true;
            }else if(marker!==219 && marker!==196 && marker!==221 && marker!==224)return false;
            pos+=length+2;
        }
        return false;
    }
    function mediaFields(body,fields,previous,kind) {
        var assets=body.attachments, prior=previous?previous.attachments:[], used=table(), uploads=table();
        if((assets!==undefined && (body.imageBase64 || body.videoBase64)) || (body.imageBase64 && body.videoBase64))
            fail("请选择一种媒体提交方式。");
        if(assets===undefined)assets=body.imageBase64?[{kind:"image",dataBase64:body.imageBase64}]:
            body.videoBase64?[{kind:"video",dataBase64:body.videoBase64}]:prior.map(function(x){return {id:x.id};});
        if(!Array.isArray(assets) || assets.length>9)fail("每篇最多放置 9 个附件，含长文封面。");
        if(!assets.length && !(fields.text||"").trim())fail("请填写正文。");
        var layout=fields.layout,placement=fields.placement;
        if(layout && !/^(grid|grid4|grid6|grid9|stack|horizontal)$/.test(layout) ||
            placement && !/^(after|before)$/.test(placement))fail("排版设置无效。");
        var types=assets.map(function(asset,i){
            if(!asset)fail("附件无效。");
            if(asset.id){
                var n=-1;
                prior.forEach(function(old,k){if(asset.id===old.id)n=k;});
                if(n<0 || used[n] || asset.dataBase64)fail("请使用原帖中的附件。");
                used[n]=true;fields["m"+i]="keep"+n;
                return prior[n].kind;
            }
            var bytes=asset.dataBase64;
            if(typeof bytes!=="string" || !bytes || bytes.length>699052 || (bytes.length===699052 && bytes.slice(-1)!=="=") ||
                (asset.kind!=="image" && asset.kind!=="video"))fail("公网测试每件图片或视频最大 512 KiB。");
            fields["m"+i]=asset.kind;
            uploads[i]=bytes;
            return asset.kind;
        });
        if(!assets.length && prior.length)fields.clearMedia=true;
        if(kind==="long"){
            if(types[0]!=="image")fail("请选择长文封面图片。");
            if(!fields.text.trim())fail("请填写长文正文。");
            function header(key,limit,message) {
                var value=body[key]===undefined && previous?previous[key]:body[key];
                if(typeof value!=="string" || !value.trim() || value.trim().length>limit ||
                    (key==="articleTitle" && /[\r\n]/.test(value.trim())))fail(message);
                fields[key]=value.trim();
            }
            header("articleTitle",80,"请填写 1 至 80 个字符的单行长文标题。");
            header("articleLead",240,"请填写 1 至 240 个字符的长文前文。");
            var end=fields.text.trim().split("\n").length, positions=body.mediaParagraphs;
            if(positions===undefined)positions=assets.slice(1).map(function(_,i){
                var kept=previous && !body.attachments && previous.mediaParagraphs;
                return kept && kept.length>i?Math.min(kept[i],end):end;
            });
            if(!Array.isArray(positions) || positions.length!==assets.length-1)fail("请为每件媒体设置插入位置。");
            positions.forEach(function(n,i){
                if(typeof n!=="number" || n%1 || n<0 || n>end)fail("插入段落无效。");
                fields["p"+(i+1)]=n;
            });
            fields.layout="stack";fields.placement="after";fields.text=fields.text.trim();
        } else if(body.articleTitle || body.articleLead || (body.mediaParagraphs||[]).length){
            fail("只有长文可以设置标题、前文和段落位置。");
        }
        return uploads;
    }
    function dispatch(r) {
        var q=queryOf(r.path),path=r.path.split("?")[0].replace(/^\/v1/,"");
        var b=r.body||{},m=r.method||"GET",s=state,u=s.me,match,id,post,comment,author,items;
        function ok(body) {return {status:200,body:body||{}};}
        function emit(op,fields,render,blob,uploads) {
            var event=merge({uid:u,op:op,created:{".sv":"timestamp"}},fields);
            var key=u+"/"+op+"/"+b.requestId;
            if(b.requestId && /^(post|repost|comment|edit)$/.test(op)){
                if(s.requests[key])return ok(required(render(s,s.requests[key])));
                event.requestId=b.requestId;
            }
            // Another device may already own this millisecond and suffix.
            // Unseen concurrent collisions still fail the create-only RTDB rule.
            var candidate=Math.max(lastId+1,Date.now()*1000+Math.floor(Math.random()*1000));
            while(candidate<9007199254740991 && events[String(candidate)])candidate++;
            if(candidate>9007199254740991 || events[String(candidate)])fail("无法生成事件编号，请检查设备时间。",503,"invalid_clock");
            lastId=candidate;
            var next=String(lastId), log=merge(table(),events);
            log[next]=merge(merge({},event),{created:Math.max(Date.now(),values(events).reduce(function(t,x){return Math.max(t,x.created+1);},0))});
            var preview=project(log);
            var writes=table();
            Object.keys(uploads||{}).forEach(function(i){writes["gallery/"+next+"/"+i]=uploads[i];});
            if(op==="post" || op==="repost"){
                writes["limits/"+u+"/"+event.slot]=next;
                if(event.requestId)writes["receipts/"+u+"/"+op+"/"+event.requestId]=next;
            } else if(op==="profile"){
                var old=s.people[u] && s.people[u].name.toLowerCase(), wanted=event.name.toLowerCase();
                if(old && old!==wanted)writes["names/"+old]=null;
                writes["names/"+wanted]=u;
                writes["handles/"+u]=next;
            } else if(op==="block"){
                writes["blocks/"+u+"/"+event.target]=next;
            }
            return {status:200,body:render?required(render(preview,next)):{},event:event,id:next,blob:blob,
                extraWrites:Object.keys(writes).length?writes:undefined};
        }
        function me(ns){return livePerson(ns,u);}
        function profile(name,bio,login) {
            name=nickname(name);
            var owner=s.names[name.toLowerCase()];
            if(owner && owner!==u)fail("昵称已被使用，请换一个。",409,"nickname_taken");
            var prior=s.people[u]||{};
            function text(key,max){
                var v=login?"":(typeof b[key]==="undefined"?prior[key]||"":b[key]);
                if(typeof v!=="string" || v.trim().length>max)fail("资料格式或长度不正确。");
                return v.trim();
            }
            var site=text("website",200),city=text("city",60);
            if(site && !/^https:\/\/[a-zA-Z0-9][a-zA-Z0-9.-]*(?::[0-9]{1,5})?(?:[\/?#][^\s\\]*)?$/.test(site))
                fail("个人网站请填写有效的 HTTPS 链接。");
            if(/[\x00-\x1f\x7f]/.test(city))fail("请检查城市名称。");
            var details={name:name,bio:text("bio",300),city:city,website:site};
            var avatar=login && path!=="/auth/register" ? undefined : b.avatar;
            if(avatar!==undefined){
                if(!validAvatar(avatar))fail("请选择系统头像或重新裁剪照片。",400,"invalid_avatar");
                if(avatar!==(prior.avatar||""))details.avatar=avatar;
            }
            return emit("profile",details,function(ns){return login?{user:me(ns)}:me(ns);});
        }
        if (path==="/auth/login" || path==="/auth/register"){
            if(s.people[u])return ok({user:me(s)});
            return profile((b.name||"访客"+u.slice(-5)).trim(),"",true);
        }
        if(path==="/revision")return ok(status(s));
        if(path==="/me" && m==="GET")return ok(me(s));
        if(path==="/me/name-availability" && m==="GET"){
            var held=s.names[nickname(q.name).toLowerCase()];
            return ok({available:!held || held===u});
        }
        if(path==="/me" && m==="PATCH")return profile(b.name===undefined?required(s.people[u]).name:b.name,b.bio,false);
        if(path==="/blocks" && m==="GET"){
            return ok(merge({items:Object.keys(s.blocks[u]||{}).map(function(k){
                return {id:k,name:s.people[k]?s.people[k].name:"已停用用户"};
            }).sort(function(a,b){return a.name.localeCompare(b.name);})},status(s)));
        }
        match=/^\/blocks\/([0-9A-Za-z_-]+)$/.exec(path);
        if((path==="/blocks" && m==="POST") || (match && m==="DELETE")){
            author=match?match[1]:b.userId;
            if(!author || author===u || !s.people[author])fail("无法操作此账号。");
            var block=!match;
            if(!!(s.blocks[u]||{})[author]===block)return ok();
            return emit("block",{target:author,value:block?1:0});
        }
        if(path==="/trends")return ok(rankings(r.serverTimeMs));
        if(path==="/me/following" || path==="/me/followers"){
            items=Object.keys(s.people).map(function(k){return livePerson(s,k);}).filter(function(x){
                return x && (path==="/me/following"?x.isFollowing:x.followsMe) &&
                    (!q.q || (x.name+" "+x.id).toLowerCase().indexOf(q.q.toLowerCase())>=0);
            });
            return ok(page(items,q,s,true));
        }
        match=/^\/users\/([0-9a-zA-Z_-]+)(\/posts|\/follow)?$/.exec(path);
        if(match){
            author=match[1]; required(s.people[author]);required(!cdFeatures.blocked(s,u,author));
            if(!match[2] && m==="GET")return ok(livePerson(s,author));
            if(match[2]==="/follow" && (m==="PUT"||m==="DELETE") && author!==u){
                return emit("follow",{target:author,value:m==="PUT"?1:0},function(ns){return livePerson(ns,author);});
            }
        }
        if(m==="GET" && (path==="/posts" || path==="/me/posts" || match && match[2]==="/posts")){
            if(q.mine==="1" || path==="/me/posts")author=u;
            var query=(q.q||"").trim(), topic=cdFeatures.topicKey(q.topic);
            if(query.length>120 && (query.length>240 ||
                query.match(/[\uD800-\uDBFF][\uDC00-\uDFFF]|[\s\S]/g).length>120))
                fail("搜索文字不能超过 120 个字符。");
            var matches=query?cdFeatures.postSearch(query):null;
            items=values(s.posts).filter(function(p){
                if(author && p.authorId!==author)return false;
                if(matches && !matches(p))return false;
                // A picked topic is a precise navigation target. Match the
                // same title, introduction, body and repost tags as the board.
                if(q.topic && !cdFeatures.topics({post:p,root:s.posts[p.originalId]||p})[topic])return false;
                return true;
            });
            var timeline=page(items,q,s,false);
            if(path==="/posts" && !author && !q.cursor && !query && q.topic===undefined)
                timeline.homeUpdates=homeUpdates(items,s,readDay(r));
            return ok(timeline);
        }
        if(path==="/notifications" && m==="GET")return ok(page(values(s.notices),q,s,false));
        match=/^\/notifications\/(\d+)(\/read)?$/.exec(path);
        if(match) {
            var notice=required(s.notices[match[1]]);
            if(match[2] && m==="POST")return notice.read?ok():emit("read",{target:notice.id});
            return ok(notice);
        }
        if(path.indexOf("/media/")===0 && m==="GET")return {status:200,body:{},mediaId:required(s.media["/v1"+path])};
        if(path==="/posts/quote" && m==="POST"){
            if(b.postId){
                post=required(s.posts[b.postId]);required(post.authorId===u);
                if(b.kind && b.kind!==post.kind)fail("已发布的贴文不能更改类型。");
                return ok(quota(s,post.kind,true).info);
            }
            return ok(quota(s,b.kind,false).info);
        }
        // Explicit export only. Do not copy a post object, profile, session, attachment
        // URL, or event record into the public, unlisted reader.
        if(m==="POST" && (match=/^\/posts\/(\d+)\/share-link$/.exec(path))){
            var row=required(s.posts[match[1]]), source=required(s.posts[row.originalId||row.id]);
            if(row.visibility!=="public" || source.visibility!=="public" ||
               row.moderationStatus!=="published" || source.moderationStatus!=="published")
                fail("此贴文不可公开分享。",403);
            if(b.version!=null && b.version!==row.version)fail("帖子已更新，请刷新后分享。",409);
            if(typeof r.publicToken!=="string" || !/^[a-f0-9]{32}$/.test(r.publicToken))
                fail("无法生成分享链接。");
            var projection={post:row.id,source:source.id,edition:s.editions[source.id],
                name:source.authorName,created:events[source.id].created,text:source.text||""};
            if(source.articleTitle)projection.title=source.articleTitle;
            if(source.articleLead)projection.lead=source.articleLead;
            if(row.originalId){
                projection.by=row.authorName;
                projection.note=row.commentary||"";
            }
            if(b.cover && source.attachments.some(function(x){return x.kind==="image";})){
                if(typeof b.cover!=="string" || b.cover.length>174764 || !/^\/9j\/[A-Za-z0-9+\/]+={0,2}$/.test(b.cover))
                    fail("请重新生成分享封面。");
                projection.cover=b.cover;
            }
            return {status:200,publicPage:projection,body:{url:"https://catsdogs-example.web.app/p/"+r.publicToken}};
        }
        match=/^\/posts\/(\d+)(?:\/(detail|reaction|repost|view|comments)(?:\/(\d+)(\/reaction)?)?)?$/.exec(path);
        var action;
        if(match){
            id=match[1]; post=required(s.posts[id]); action=match[2];
            if(match[3]){
                comment=required(s.comments[match[3]]);
                required(comment.postId===id);
                if(match[4])action="reaction";
            }
        }
        if((path==="/posts" || action==="repost") && m==="POST"){
            if(b.visibility && b.visibility!=="public")fail("公网测试仅支持公开内容，私密内容请保存在草稿中。");
            var category=b.kind||"standard";
            if(action && category!=="standard")fail("转发使用短动态名额。");
            var saved=b.requestId && s.requests[u+"/"+(action||"post")+"/"+b.requestId];
            if(saved)return ok(required(s.posts[saved]));
            if(b.requestId && !/^[a-zA-Z0-9_-]{1,80}$/.test(b.requestId))fail("提交标识无效。");
            var available=quota(s,category,false);
            if(!available.slot)fail(category==="long"?"本周已发布 1 篇长篇，下周可再发。":"今天已发布 3 条短动态，明天可再发。",429,"quota_exhausted");
            if((b.text||"").length>(category==="long"?20000:3000))fail("正文超出长度限制。");
            var f={kind:category,slot:available.slot,text:b.text||"",deviceModel:b.deviceModel,locationCity:b.locationCity,
                layout:b.layout,placement:b.placement};
            var parts=b.attachments||[], image=b.imageBase64;
            if(action)f.target=post.originalId||id;
            if(action && (image || b.videoBase64 || parts.length || b.articleTitle || b.articleLead))fail("转发保留原帖附件。");
            var uploads=action?null:mediaFields(b,f,null,category);
            // Keep the legacy single PNG upload and approved warm-cache protocol.
            image=uploads && f.m0==="image" && !f.m1 && category==="standard" &&
                uploads[0].indexOf("iVBORw0KGgo")===0?uploads[0]:undefined;
            if(image){
                delete f.m0;uploads=null;
                // This is session-local data supplied by the native download path.
                // Never send the cached bytes to the event stream. Rules re-check
                // the original against the current approval on every reference.
                var cached=r.cachedImage, original=cached && events[cached.id];
                if(!action && original && original.op==="post" && original.blob==="image" &&
                   cached.data===image && /^[1-9][0-9]{15}$/.test(cached.id)){
                    f.imageRef=cached.id;
                    image=undefined;
                } else f.blob="image";
            }
            return emit(action||"post",f,function(ns,k){return ns.posts[k];},image,uploads);
        }
        if(match) {
            if(m==="GET"){
                if(!action)return ok(post);
                if(comment)return ok(comment);
                var comments=page(values(s.comments).filter(function(c){return c.postId===id;}),q,s,true);
                if(action==="comments")return ok(comments);
                if(action==="detail"){
                    var selected=q.selected?required(s.comments[q.selected]):null;
                    if(selected)required(selected.postId===id);
                    return ok(merge(status(s),{post:post,comments:comments,selected:selected}));
                }
            }
            if(!action && m==="PATCH" && post.authorId===u && !post.originalId){
                if(b.visibility && b.visibility!=="public")fail("公网测试不支持更改可见性。");
                if(b.requestId && s.requests[u+"/edit/"+b.requestId])return ok(post);
                if(b.version!==post.version)fail("帖子已更改，请重新打开。",409,"version_conflict");
                if(b.kind && b.kind!==post.kind)fail("已发布的贴文不能更改类型。");
                if((b.text||"").length>(post.kind==="long"?20000:3000))fail("正文超出长度限制。");
                var edit={target:id,text:b.text||"",version:b.version,layout:b.layout,placement:b.placement};
                var files=mediaFields(b,edit,post,post.kind);
                return emit("edit",edit,function(ns){return ns.posts[id];},undefined,files);
            }
            if(action==="view" && m==="PUT"){
                if(post.authorId===u || (s.myReadDays[id]||{})[readDay(r)])return ok();
                return emit("view",{target:id});
            }
            if(action==="comments" && m==="POST" && !comment){
                if(!b.audioBase64 && !(b.text||"").trim())fail("请输入评论。");
                if(b.audioBase64 && b.audioBase64.length>699052)fail("语音超过 512 KB。");
                return emit("comment",{target:id,text:b.text||"",parentId:b.parentId||undefined,
                    blob:b.audioBase64?"audio":undefined},function(ns,k){return ns.comments[k];},b.audioBase64);
            }
            if(action==="reaction" && m==="PUT"){
                var target=comment||post;
                if(target.myReaction===b.value)return ok(target);
                return emit("vote",{target:target.id,value:b.value},function(ns){
                    return merge(merge({},comment?ns.comments[comment.id]:ns.posts[id]),
                        {reactionBaseRevision:s.revision,reactionRevision:ns.revision});
                });
            }
        }
        fail("此功能暂未接入美国免费测试环境。",501);
    }
    function request(input){
        try{return JSON.stringify(dispatch(JSON.parse(input)));}
        catch(e){if(e.status)return JSON.stringify(e);throw e;}
    }
    return {reset:reset,apply:apply,request:request};
}());
function liveReset(input){return liveRoom.reset(input);}
function liveApply(input){return liveRoom.apply(input);}
function liveRequest(input){return liveRoom.request(input);}
