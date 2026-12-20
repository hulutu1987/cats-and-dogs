package com.example.catsdogs

import android.content.Context
import android.view.View
import android.widget.LinearLayout
import org.json.JSONObject

internal class PetCounts private constructor(val cat: Int, val dog: Int) {
    val spoken: String get() = "猫猫赞 $cat，狗狗赞 $dog"

    companion object {
        fun read(cat: Any?, dog: Any?): PetCounts? {
            if (cat !is Int || dog !is Int || cat < 0 || dog < 0 || (cat == 0 && dog == 0)) return null
            return PetCounts(cat, dog)
        }

        fun forTrend(topic: JSONObject) = read(topic.opt("catLikes"), topic.opt("dogLikes"))
        fun forPost(post: JSONObject) = read(post.opt(Pet.CAT.field), post.opt(Pet.DOG.field))
    }
}

/** A passive pair of metrics. Tapping anywhere on the parent opens the topic or post. */
internal fun Context.petTotals(counts: PetCounts): LinearLayout = row().apply {
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
    for (pet in Pet.entries) {
        val count = if (pet == Pet.CAT) counts.cat else counts.dog
        addView(petIcon(pet, count > 0), LinearLayout.LayoutParams(dp(19), dp(19)).apply {
            if (pet == Pet.DOG) marginStart = dp(15)
        })
        addView(label(smallMetric(count), 13, getColor(pet.color), true),
            LinearLayout.LayoutParams(-2, -2).apply { marginStart = dp(4) })
    }
}
