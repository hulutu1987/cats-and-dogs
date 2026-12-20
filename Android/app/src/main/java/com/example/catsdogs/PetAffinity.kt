package com.example.catsdogs

import android.app.AlertDialog
import android.content.Context
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.widget.ImageView
import android.widget.LinearLayout
import org.json.JSONObject

/** Percentages and camp are calculated by the service, never by local tap counts. */
internal class PetAffinity private constructor(
    val cat: Int, val dog: Int, val samples: Int, val camp: String, val title: String
) {
    companion object {
        fun validated(cat: Int, dog: Int, samples: Int, camp: String): PetAffinity? {
            if (cat !in 0..100 || dog !in 0..100 || cat + dog != 100 || samples < 0) return null
            if (samples == 0 && cat != 50) return null
            if ((samples < 3) != (camp == "exploring")) return null
            val title = when (camp) {
                "exploring" -> "探索中"
                "balanced" -> "猫狗均衡"
                "cat" -> "猫系 · 安静观察"
                "dog" -> "狗系 · 热情交流"
                else -> return null
            }
            return PetAffinity(cat, dog, samples, camp, title)
        }

        fun read(profile: JSONObject): PetAffinity? {
            val data = profile.optJSONObject("petAffinity") ?: return null
            return validated(data.opt("cat") as? Int ?: return null, data.opt("dog") as? Int ?: return null,
                data.opt("samples") as? Int ?: return null, data.string("camp"))
        }
    }
}

internal fun scoreExplanation(detail: String): String =
    detail.takeIf { "猫猫赞" in it && "狗狗赞" in it }
        ?: "综合分汇总近 30 天的公开阅读与互动。当前服务暂未提供新版评分细则。"

internal fun Context.petIcon(pet: Pet, filled: Boolean = true) = ImageView(this).apply {
    setImageResource(if (filled) pet.filled else pet.outline)
    scaleType = ImageView.ScaleType.FIT_CENTER
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
}

private fun MainActivity.petExplanation() {
    val message = """
        猫系 · 安静观察
        阅读他人的公开贴文、发布原创和送出猫猫赞，反映你对阅读与独立创作的兴趣。

        狗系 · 热情交流
        公开转发、在他人的贴文下评论或回复、送出狗狗赞，反映你对互动与分享的兴趣。

        两种赞都表示喜欢，每条贴文或评论可选一种，再点一次取消。兴趣值按当前选择计算。

        服务统计近 30 个 UTC 日的有效记录。同一原帖的阅读和评论每天各计一次，转发只计一次。每条有效记录计一次，排除自刷和不可见内容。

        起点各为 50%。记录不足 3 次时显示「探索中」。兴趣值自动更新，仅你可见。
    """.trimIndent()
    dialog(AlertDialog.Builder(this).setTitle("猫狗兴趣值怎么算？").setMessage(message)
        .setPositiveButton("知道了", null).create())
}

private fun MainActivity.petSide(pet: Pet, percent: Int?): LinearLayout {
    val cat = pet == Pet.CAT
    val caption = if (cat) "猫系" else "狗系"
    val end = if (cat) Gravity.START else Gravity.END
    val compact = resources.configuration.screenWidthDp < 360 || resources.configuration.fontScale > 1.2
    val avatar = petIcon(pet).apply {
        background = shape(getColor(pet.soft), 18)
        val gap = dp(if (compact) 5 else 7)
        setPadding(gap,gap,gap,gap)
    }
    val value = if (percent != null) "$percent%" else "—"
    val copy = col().apply {
        gravity = end
        addView(label(caption, 13, muted, true))
        addView(label(value, if (compact) 21 else 26, getColor(pet.color), true))
    }
    val vertical = resources.configuration.fontScale > 1.35 || resources.configuration.screenWidthDp < 325
    val side = dp(if (compact) 40 else 50)
    val params = LinearLayout.LayoutParams(side,side).apply {
        if (!vertical) {
            if (cat) marginEnd = dp(9) else marginStart = dp(9)
        }
    }
    return (if (vertical) col() else row()).apply {
        gravity = end or Gravity.CENTER_VERTICAL
        if (cat || vertical) addView(avatar,params)
        addView(copy)
        if (!cat && !vertical) addView(avatar,params)
        contentDescription = caption + if (percent == null) "暂无数据" else value
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
    }
}

private fun MainActivity.petBar(summary: PetAffinity?) = row().apply {
    background = shape(stroke, 8)
    clipToOutline = true
    importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    if (summary != null) {
        fun band(color: Int, percentage: Int) {
            if (percentage == 0) return
            addView(View(context).apply { setBackgroundColor(getColor(color)) },
                LinearLayout.LayoutParams(0, -1, percentage.toFloat()))
        }
        band(R.color.pet_cat, summary.cat)
        band(R.color.pet_dog, summary.dog)
    }
}

internal fun MainActivity.interestCard(profile: JSONObject): LinearLayout {
    val data = PetAffinity.read(profile)
    val campColor = when (data?.camp) {
        "cat" -> getColor(R.color.pet_cat)
        "dog" -> getColor(R.color.pet_dog)
        else -> ink
    }
    val compact = resources.configuration.screenWidthDp < 360 || resources.configuration.fontScale > 1.15
    return col().apply {
        background = GradientDrawable(GradientDrawable.Orientation.LEFT_RIGHT,
            intArrayOf(getColor(R.color.pet_cat_surface), getColor(R.color.pet_dog_surface))).apply {
            cornerRadius = dp(21).toFloat()
            setStroke(dp(1), this@interestCard.stroke)
        }
        setPadding(dp(16),dp(6),dp(16),dp(14))
        add(row().apply {
            flex(label("猫狗兴趣值", 18, ink, true))
            addView(link("说明") { petExplanation() }.apply { contentDescription="猫狗兴趣值说明" })
        })
        add(row().apply {
            flex(petSide(Pet.CAT, data?.cat))
            flex(petSide(Pet.DOG, data?.dog))
        }, 4)
        add(petBar(data), 13, 9)
        val status = data?.title ?: "暂不可用"
        val text = when (data?.samples) {
            null -> "等待服务提供数据"
            0 -> "尚无记录 · 各 50% 起步"
            else -> "近 30 天 · " + data.samples + " 次"
        }
        val info = label(text,13,muted)
        val title = label(status,15,campColor,true)
        if (compact) {
            add(title,11)
            add(info,4)
        } else add(row().apply { flex(title); addView(info) }, 12)
    }
}
