package com.example.catsdogs

import java.io.File
import java.util.Base64
import org.junit.Assert.*
import org.junit.Test
import org.mozilla.javascript.Context

/** Exercise the embedded production model in Rhino without signing a user in. */
class AvatarProjectionTest {
    @Test fun avatarRegistrationUpdateAndClearSurviveReplay() {
        val cx = Context.enter()
        try {
            cx.optimizationLevel = -1
            cx.languageVersion = Context.VERSION_ES6
            cx.setClassShutter { false }
            val scope = cx.initSafeStandardObjects()
            fun eval(source: String) = cx.evaluateString(scope, source, "avatar-test", 1, null)
            val script = generateSequence(File("").absoluteFile) { it.parentFile }
                .map { File(it, "Service/deploy/full/live.js") }.first { it.isFile }
            eval(script.readText())
            eval("""
                var log={}, time=Date.now();
                function replay() {
                    liveReset(JSON.stringify({uid:"avatar_user"}));
                    liveApply(JSON.stringify({path:"/", data:log}));
                }
                function api(path, method, body) {
                    var result = JSON.parse(liveRequest(JSON.stringify({path:"/v1"+path,method:method,body:body})));
                    if (result.status !== 200) throw new Error("Unexpected response " + result.status);
                    if (result.event) {
                        result.event.created = ++time;
                        log[result.id]=result.event;
                        liveApply(JSON.stringify({path:"/"+result.id, data:result.event}));
                    }
                    return result.body;
                }
                replay();
            """)
            assertEquals("cat_09", eval("api('/auth/register','POST',{name:'小猫',avatar:'cat_09'}).user.avatar"))
            assertEquals("dog_10", eval("api('/me','PATCH',{avatar:'dog_10'}).avatar"))
            val wire = "jpeg:" + Base64.getEncoder().encodeToString(jpegWithoutMetadata(avatarFixture()))
            assertEquals(wire, eval("api('/me','PATCH',{avatar:'" + wire + "'}).avatar"))
            assertEquals(wire, eval("api('/me','PATCH',{bio:'hello'}); replay();api('/me','GET',{}).avatar"))
            assertEquals("hello", eval("api('/me','PATCH',{avatar:''}).bio"))
            assertEquals(true, eval("replay(); !api('/me','GET',{}).avatar"))
        } finally { Context.exit() }
    }
}
