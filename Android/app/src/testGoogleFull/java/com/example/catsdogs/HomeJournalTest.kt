package com.example.catsdogs

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.mozilla.javascript.Context
import java.io.File

/** Replay the Google client projection using the same Rhino runtime and disposable events. */
class HomeJournalTest {
    @Test fun foregroundAndResumeOnlyAnnounceNewAuthorizedPosts() {
        val cx = Context.enter()
        try {
            cx.optimizationLevel = -1
            cx.languageVersion = Context.VERSION_ES6
            cx.setClassShutter { false }
            val scope = cx.initSafeStandardObjects()
            fun eval(source: String) = cx.evaluateString(scope, source, "fixture", 1, null)
            val script = generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "Service/deploy/full/live.js") }.first { it.isFile }
            eval(script.readText())
            eval("""
                var day=86400000, now=21000*day+3600000, id=1800000000000000, log={};
                function put(uid,op,data,time) {
                    var key=String(++id); data.uid=uid;data.op=op;data.created=time||now;
                    log[key]=data; return key;
                }
                function list() {
                    liveReset(JSON.stringify({uid:'reader'}));
                    liveApply(JSON.stringify({path:'/',data:log}));
                    var response=JSON.parse(liveRequest(JSON.stringify({
                        path:'/v1/posts',method:'GET',serverTimeMs:now
                    }))).body;
                    return [response.items[0]].concat(response.homeUpdates).map(function(p){
                        return p.id+'|'+p.createdAt+'|'+p.authorName+'|'+p.authorId;
                    }).join(';');
                }
                ['reader','followed','frequent','other'].forEach(function(uid) {
                    put(uid,'profile',{name:uid},now-3*day);
                });
                for(var i=0;i<3;i++){
                    var older=put('frequent','post',{text:'Older '+i},now-2*day);
                    put('reader','view',{target:older},now-(i===2?0:day));
                }
                put('reader','follow',{target:'followed',value:1});
                put('followed','post',{text:'Previous post'});
            """)
            fun feed(): HomeSnapshot {
                val rows = (eval("list()") as String).split(';').map {
                    val parts = it.split('|')
                    HomeUpdate(HomePosition.parse(parts[1].toDouble(), parts[0])!!, parts[2], parts[3])
                }
                return HomeSnapshot(rows.first().position, rows.drop(1))
            }
            val first = HomeUpdateState().reconcile(feed())
            assertTrue(first.pending.isEmpty())
            val follow = (eval("put('followed','post',{text:'New'})") as String).toLong()
            val regular = (eval("put('frequent','post',{text:'More'})") as String).toLong()
            eval("put('other','post',{text:'Unrelated'})")
            val snapshot = feed()
            val pending = first.reconcile(snapshot)
            assertEquals(listOf(regular, follow), pending.pending)
            val stack = snapshot.relevant.filter { it.position.id in pending.pending }.homeAvatarStack()
            assertEquals(listOf("frequent", "followed"), stack.map { it.authorId })
            val tapped = pending.acknowledged(pending.displayedBatch(regular))
            assertTrue(HomeUpdateState.decode(tapped.encode()).reconcile(feed()).pending.isEmpty())
            val opened = pending.opened(snapshot.relevant.first().position)
            assertEquals(listOf(follow), HomeUpdateState.decode(opened.encode()).reconcile(feed()).pending)
            eval("put('followed','block',{target:'reader',value:1})")
            assertTrue(opened.reconcile(feed()).pending.isEmpty())
        } finally {
            Context.exit()
        }
    }
}
