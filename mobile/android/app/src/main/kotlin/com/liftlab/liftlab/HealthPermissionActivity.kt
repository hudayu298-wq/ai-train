package com.liftlab.liftlab

import android.app.Activity
import android.os.Bundle
import android.widget.ScrollView
import android.widget.TextView

class HealthPermissionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        title = "练伴健康数据权限"
        val explanation = TextView(this).apply {
            textSize = 17f
            val padding = (24 * resources.displayMetrics.density).toInt()
            setPadding(padding, padding, padding, padding)
            text = "练伴可在你主动导入时单独读取体重，用于体重趋势和另行授权的营养校准。体重不参与后台同步。练伴还可读取 Health Connect 中的睡眠、静息心率和心率变异性 (RMSSD)，用来展示个人恢复趋势。确认导入后，选中的记录会保存到你的练伴账号。\n\n" +
                "可在系统中撤销 Health Connect 权限。已导入的副本可从练伴的「健康与恢复 → 记录管理」删除。练伴的保存授权与允许 AI 读取健康摘要的授权分开管理。"
        }
        setContentView(ScrollView(this).apply { addView(explanation) })
    }
}
