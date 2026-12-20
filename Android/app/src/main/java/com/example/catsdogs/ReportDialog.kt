package com.example.catsdogs

import android.app.AlertDialog
import android.view.View
import android.widget.ScrollView
import org.json.JSONObject

internal fun MainActivity.reportDialog(target: ReportTarget) {
    val reasons = buildList {
        addAll(listOf("骚扰或攻击", "垃圾或欺诈内容", "侵犯权利", "不适宜的公开内容", "儿童安全"))
        if (target.isPost) add("疑似 AI 生成图片或视频")
        add("其他")
    }.toTypedArray()
    dialog(AlertDialog.Builder(this).setTitle("举报原因").setItems(reasons) { _, index ->
        confirmReport(target, reasons[index])
    }.setNegativeButton("取消", null).create())
}

private fun MainActivity.confirmReport(target: ReportTarget, reason: String) {
    val panel = col().apply { pad(20, 8) }
    panel.add(label(reason, 16, ink, true))
    val notes = field("补充说明（选填）", multiline = true, limit = 480)
    panel.add(notes, 10)
    val issue = label("", 14, getColor(R.color.danger)).apply {
        visibility = View.GONE
        accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
    }
    panel.add(issue, 8)
    val form = AlertDialog.Builder(this).setTitle("举报内容")
        .setView(ScrollView(this).apply { addView(panel) })
        .setNegativeButton("取消", null).setPositiveButton("提交举报", null).create()
    dialog(form) { editorClosed(form) }
    reportEditor = form
    val submit = form.getButton(AlertDialog.BUTTON_POSITIVE)
    val cancel = form.getButton(AlertDialog.BUTTON_NEGATIVE)
    fun busy(value: Boolean) {
        form.setCancelable(!value)
        submit.isEnabled = !value
        cancel.isEnabled = !value
        notes.isEnabled = !value
        submit.text = if (value) "提交中…" else "提交举报"
    }
    submit.setOnClickListener {
        if (!submit.isEnabled) return@setOnClickListener
        val payload = JSONObject(target.submission(reason, notes.text.toString()))
        busy(true)
        issue.visibility = View.GONE
        task({
            ReportTarget.receipt(api.request("/reports", "POST", payload).string("id"))
        }, { receipt ->
            val result = col().apply { pad(20, 8) }
            result.add(label("回执编号", 15, muted))
            result.add(label(receipt, 22, ink, true).apply { setTextIsSelectable(true) }, 6)
            result.add(label("处理结果将显示在互动通知中。如需补充说明，请在「我 → 设置 → 帮助与反馈」提供回执编号。", 15), 12)
            dialog(AlertDialog.Builder(this).setTitle("举报已提交")
                .setView(ScrollView(this).apply { addView(result) })
                .setPositiveButton("完成", null).create())
        }, { error ->
            busy(false)
            issue.text = message(error)
            issue.visibility = View.VISIBLE
        })
    }
}
