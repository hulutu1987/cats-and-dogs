package com.example.catsdogs

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.view.Gravity
import android.view.View
import android.view.Window
import android.view.inputmethod.BaseInputConnection
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast

internal fun Activity.stickerButton(input: EditText, limit: Int) =
    iconButton("添加猫狗表情", R.drawable.ui_sticker, getColor(R.color.accent)) {
        if (input.isEnabled && input.isAttachedToWindow) showStickers(input, limit)
    }

private fun Activity.showStickers(input: EditText, limit: Int) {
    val sheet = Dialog(this)
    sheet.requestWindowFeature(Window.FEATURE_NO_TITLE)
    sheet.setCanceledOnTouchOutside(true)
    val panel = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(dp(12), dp(12), dp(12), dp(14))
        background = shape(getColor(R.color.surface), 28)
        accessibilityPaneTitle = "猫狗表情"
    }
    val tabs = LinearLayout(this).apply { gravity = Gravity.CENTER_VERTICAL }
    panel.addView(tabs)
    val scroll = ScrollView(this)
    val grid = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
    scroll.addView(grid)
    panel.addView(scroll, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })

    fun insert(sticker: Sticker) {
        if (!input.isEnabled || !input.isAttachedToWindow) { sheet.dismiss(); return }
        val text = input.text
        val range = StickerCodes.selection(text, input.selectionStart, input.selectionEnd)
        if (!StickerCodes.fits(text, range, sticker.code, limit)) {
            Toast.makeText(this, "添加表情后会超过 $limit 字上限", Toast.LENGTH_SHORT).show()
            return
        }
        BaseInputConnection.removeComposingSpans(text)
        text.replace(range.first, range.last + 1, sticker.code)
        input.setSelection((range.first + sticker.code.length).coerceAtMost(text.length))
        input.requestFocus()
        sheet.dismiss()
    }

    fun tab(pack: List<Sticker>) = actionButton(pack.first().pet, ActionStyle.INLINE).apply {
        contentDescription = pack.first().pet
        textSize = 15f
        val pet = if (pack === StickerCodes.cats) Pet.CAT else Pet.DOG
        setTextColor(getColor(pet.color))
        val face = getDrawable(pet.filled)?.mutate()
        face?.setBounds(0, 0, dp(23), dp(23))
        setCompoundDrawablesRelative(face, null, null, null)
        compoundDrawablePadding = dp(5)
        gravity = Gravity.CENTER
        tabs.addView(this, LinearLayout.LayoutParams(0, -2, 1f))
    }
    val cats = tab(StickerCodes.cats)
    val dogs = tab(StickerCodes.dogs)
    tabs.addView(iconButton("关闭表情面板", R.drawable.ui_sticker_close) { sheet.dismiss() })

    fun showPack(pack: List<Sticker>) {
        cats.isSelected = pack === StickerCodes.cats
        dogs.isSelected = !cats.isSelected
        cats.background = ripple(if (cats.isSelected) getColor(Pet.CAT.soft) else Color.TRANSPARENT, 24)
        dogs.background = ripple(if (dogs.isSelected) getColor(Pet.DOG.soft) else Color.TRANSPARENT, 24)
        grid.removeAllViews()
        val columns = with(resources.configuration) {
            when {
                screenHeightDp < 480 && screenWidthDp >= 520 && fontScale < 1.8f -> 6
                screenWidthDp < 340 || (screenWidthDp < 460 && fontScale > 1.4f) -> 3
                else -> 4
            }
        }
        for (chunk in pack.chunked(columns)) {
            val line = LinearLayout(this)
            grid.addView(line)
            for (sticker in chunk) {
                val item = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    gravity = Gravity.CENTER
                    contentDescription = sticker.pet + sticker.mood
                    isFocusable = true
                    setPadding(dp(3), dp(7), dp(3), dp(7))
                    background = ripple(Color.TRANSPARENT, 18)
                    setOnClickListener { insert(sticker) }
                }
                item.addView(ImageView(this).apply {
                    setImageResource(sticker.drawable)
                    scaleType = ImageView.ScaleType.FIT_CENTER
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                }, LinearLayout.LayoutParams(-1, dp(66)))
                item.addView(TextView(this).apply {
                    text = sticker.mood
                    setTextColor(getColor(R.color.text_primary))
                    textSize = 13f
                    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
                }, LinearLayout.LayoutParams(-2, -2).apply { topMargin = dp(3) })
                line.addView(item, LinearLayout.LayoutParams(0, -2, 1f))
            }
        }
        scroll.scrollTo(0, 0)
    }
    cats.setOnClickListener { showPack(StickerCodes.cats) }
    dogs.setOnClickListener { showPack(StickerCodes.dogs) }
    showPack(StickerCodes.cats)

    // The picker can also be nested in a voice comment or repost dialog.
    val listener = object : View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(v: View) = Unit
        override fun onViewDetachedFromWindow(v: View) = sheet.dismiss()
    }
    input.addOnAttachStateChangeListener(listener)
    sheet.setOnDismissListener { input.removeOnAttachStateChangeListener(listener) }
    sheet.setContentView(panel)
    sheet.window?.apply {
        setBackgroundDrawableResource(android.R.color.transparent)
        setGravity(Gravity.BOTTOM)
        setLayout(minOf(dp(520), dp(resources.configuration.screenWidthDp) - dp(16)), -2)
        attributes = attributes.apply { y = dp(8) }
    }
    sheet.show()
}
