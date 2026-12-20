package com.example.catsdogs

import android.content.Context
import android.view.View
import android.view.ViewTreeObserver
import android.widget.*
import java.util.Locale

private fun MainActivity.readingSettings() = getSharedPreferences("reading_settings", Context.MODE_PRIVATE)

internal fun MainActivity.forgetDeletedAccountSettings(owner: String) {
    val prefs = readingSettings()
    val keys = settingsForDeletedAccount(owner, prefs.all.keys)
    if (keys.isNotEmpty()) {
        val edit = prefs.edit()
        keys.forEach { edit.remove(it) }
        edit.apply()
    }
}

internal fun MainActivity.setting(key: String, default: Boolean=true): Boolean =
    readingSettings().getBoolean(me.string("id")+":"+key,default)
internal fun MainActivity.setSetting(key: String,value: Boolean) {
    readingSettings().edit().putBoolean(me.string("id")+":"+key,value).apply()
}

internal fun MainActivity.originalLanguages():Set<String> =
    readingSettings().getStringSet(me.string("id")+":originalLanguages",emptySet())?.toSet().orEmpty()
internal fun MainActivity.saveOriginalLanguages(value:Set<String>) {
    readingSettings().edit().putStringSet(me.string("id")+":originalLanguages",value.toSet()).apply()
}

internal var MainActivity.composerTarget: String
    get() = readingSettings().getString(me.string("id") + ":composerTarget", null)?.let(::translationLanguage) ?: "en"
    set(tag) { readingSettings().edit().putString(me.string("id") + ":composerTarget", tag).apply() }

internal class InlineLanguage(private val app: MainActivity) {
    private val workers=java.util.concurrent.Executors.newFixedThreadPool(2)
    private val cache=android.util.LruCache<String,Translated>(96)
    private val cancellations=mutableSetOf<()->Unit>()
    fun reset() { cancellations.toList().forEach { it() }; cancellations.clear(); cache.evictAll() }
    fun close() { reset(); workers.shutdownNow() }
    fun attach(parent:LinearLayout,view:TextView,original:String,post:String,comment:String="",formatter:(String)->CharSequence={ it },part:String="") {
        if(!app.aiAllowed("aiTranslation") || StickerCodes.pattern.replace(original, "").isBlank()) return
        val target=app.resources.configuration.locales[0]
        val targetTag=target.toLanguageTag()
        val key=app.me.string("id")+"|"+post+"|"+comment+"|"+targetTag+"|"+part+"|"+original
        val control=app.link("使用 Google 翻译"){ }.apply { gravity=android.view.Gravity.START or android.view.Gravity.CENTER_VERTICAL; minHeight=app.dp(44); setPadding(0,0,0,0) }
        val attribution = app.translationAttribution().apply { visibility = View.GONE }
        parent.addView(attribution, LinearLayout.LayoutParams(-2,-2).apply { topMargin=app.dp(4) })
        val tools=app.row(); tools.addView(control)
        val menu=app.iconButton("翻译选项",R.drawable.ui_more,app.muted){ }.apply { visibility=View.GONE }
        tools.addView(menu); parent.add(tools)
        var value:String?=null
        var translated=false
        var busy=false
        var source:String?=null
        var autoStarted=false
        val marker=app.pageId
        fun valid()=app.foreground && app.pageId==marker && control.isAttachedToWindow && app.aiAllowed("aiTranslation")
        fun languageKey()=Locale.forLanguageTag(source.orEmpty()).language.takeIf { it.isNotEmpty() && it!="und" }
        fun setSource(tag:String?) {
            source=tag
            menu.visibility=if(languageKey()!=null && languageKey()!=target.language) View.VISIBLE else View.GONE
        }
        menu.setOnClickListener {
            val language=languageKey() ?: return@setOnClickListener
            val name=Locale.forLanguageTag(language).getDisplayLanguage(Locale.SIMPLIFIED_CHINESE)
            val saved=app.originalLanguages()
            val has=language in saved
            android.widget.PopupMenu(app,menu).apply {
                this.menu.add(if(has) "恢复自动翻译"+name else "总是显示"+name+"原文")
                setOnMenuItemClickListener {
                    app.saveOriginalLanguages(if(has)saved-language else saved+language)
                    app.reload(); true
                }
                show()
            }
        }
        fun present(result:String,manual:Boolean) {
            if(!valid()) return
            attribution.visibility=View.GONE
            value=result; busy=false; control.isEnabled=true
            if(result.trim()==original.trim()) {
                view.text=formatter(original); tools.visibility=View.GONE
            } else if(!manual && languageKey() in app.originalLanguages()) {
                translated=false; view.text=formatter(original); control.setText(R.string.ai_translate_with_google)
            } else {
                attribution.visibility=View.VISIBLE
                translated=true; view.text=formatter(result); control.text="已翻译 · 查看原文"
                control.contentDescription="已译为"+target.displayLanguage+"，查看原文"
            }
        }
        var work: java.util.concurrent.Future<*>? = null
        val cancel = { work?.cancel(true); Unit }
        control.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v: View) { cancellations.add(cancel) }
            override fun onViewDetachedFromWindow(v: View) { cancel(); cancellations.remove(cancel) }
        })
        fun request(manual: Boolean, authorizeDownload: Boolean = false) {
            if (busy || !valid()) return
            cache.get(key)?.let { setSource(it.language); present(it.text,manual); return }
            busy = true; control.isEnabled = false
            control.setText(if (authorizeDownload) R.string.ai_translation_downloading else R.string.ai_translation_preparing)
            val detected = source
            work = workers.submit {
                val response = runCatching {
                    translateOnDevice(original, targetTag, detected, authorizeDownload)
                }
                app.runOnUiThread {
                    if (!valid()) return@runOnUiThread
                    busy = false; control.isEnabled = true
                    response.fold({ result ->
                        setSource(result.language); cache.put(key, result); present(result.text, manual)
                    }, { error ->
                        view.text = formatter(original)
                        if (error is NeedsTranslationPack) {
                            setSource(error.language); control.setText(R.string.ai_translate_download)
                            if (manual) {
                                app.confirmTranslationDownload(error) { request(true, true) }
                            }
                        } else {
                            control.setText(if (error is NoTranslation) R.string.ai_translation_unsupported else R.string.ai_translation_retry)
                        }
                    })
                }
            }
        }
        control.setOnClickListener {
            if(value==null) request(true) else {
                translated=!translated; attribution.visibility=if(translated) View.VISIBLE else View.GONE; view.text=formatter(if(translated)value.orEmpty() else original)
                control.text=if(translated)"已翻译 · 查看原文" else "显示译文"; control.contentDescription=control.text
            }
        }
        fun detectVisible() {
            if(autoStarted || !valid() || !control.getLocalVisibleRect(android.graphics.Rect()) && !view.getLocalVisibleRect(android.graphics.Rect())) return
            autoStarted=true
            val joins=app.setting("autoTranslate")
            work = workers.submit {
                val detected = runCatching { localLanguage(original) }.getOrNull()
                app.runOnUiThread {
                    if(valid()) {
                        setSource(detected)
                        if(source!=null && Locale.forLanguageTag(source!!).language==target.language) tools.visibility=View.GONE
                        else if(joins && detected!=null && !busy && value==null && languageKey() !in app.originalLanguages()) request(false)
                    }
                }
            }
        }
        val scrollListener=ViewTreeObserver.OnScrollChangedListener { detectVisible() }
        control.addOnAttachStateChangeListener(object:View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(v:View) { v.viewTreeObserver.addOnScrollChangedListener(scrollListener); v.post { detectVisible() } }
            override fun onViewDetachedFromWindow(v:View) { if(v.viewTreeObserver.isAlive) v.viewTreeObserver.removeOnScrollChangedListener(scrollListener) }
        })
    }
}
