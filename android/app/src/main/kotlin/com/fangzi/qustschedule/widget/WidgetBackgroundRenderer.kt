package com.fangzi.qustschedule.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import com.fangzi.qustschedule.R
import kotlin.math.roundToInt

/**
 * 为 RemoteViews 类小组件提供纯矢量零位图卡片背景绑定（6 档圆角 `<shape>` +
 * `setColorFilter`/`setImageAlpha`，根除 API 24–30 1MB Binder 超限风险），
 * 以及与当前屏幕方向一致的真实尺寸解析（竖屏高取 MAX_HEIGHT、横屏宽取 MAX_WIDTH）。
 */
internal object WidgetBackgroundRenderer {

    fun resolveSizeDp(
        context: Context,
        options: Bundle?,
        defaultWidthDp: Int,
        defaultHeightDp: Int,
    ): Pair<Int, Int> {
        if (options == null) return defaultWidthDp to defaultHeightDp
        val isLandscape =
            context.resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        val minW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 0)
        val maxW = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, 0)
        val minH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 0)
        val maxH = options.getInt(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, 0)

        val w = if (isLandscape) {
            if (maxW > 0) maxW else if (minW > 0) minW else defaultWidthDp
        } else {
            if (minW > 0) minW else if (maxW > 0) maxW else defaultWidthDp
        }
        val h = if (isLandscape) {
            if (minH > 0) minH else if (maxH > 0) maxH else defaultHeightDp
        } else {
            if (maxH > 0) maxH else if (minH > 0) minH else defaultHeightDp
        }
        return w to h
    }

    /**
     * 当存在可见圆角卡片底色时，内容边缘需至少避开圆角弦高（约 0.30 × R）以免角落文字/列表戳出边框；
     * 0% 纯透明模式无圆角裁切，直接归零。
     */
    fun cornerClearanceDp(style: WidgetStyleData): Float =
        if (style.backgroundOpacity <= 0.01f) 0f else style.cornerRadius * 0.30f

    /** 将 `[8, 28]dp` 圆角量化至 6 档纯矢量圆角值（8/12/16/20/24/28dp），与 Dart 预览 1:1 对齐。 */
    internal fun quantizedCornerRadiusDp(cornerRadiusDp: Float): Float {
        val bucket = ((cornerRadiusDp - 8f) / 4f).roundToInt().coerceIn(0, 5)
        return (8 + bucket * 4).toFloat()
    }

    /** 将 `[8, 28]dp` 圆角量化至 6 档纯矢量 `<shape>`（8/12/16/20/24/28dp）。 */
    internal fun cardShapeDrawableRes(cornerRadiusDp: Float): Int {
        val bucket = ((cornerRadiusDp - 8f) / 4f).roundToInt().coerceIn(0, 5)
        return when (bucket) {
            0 -> R.drawable.widget_week_card_r8
            1 -> R.drawable.widget_week_card_r12
            2 -> R.drawable.widget_week_card_r16
            3 -> R.drawable.widget_week_card_r20
            4 -> R.drawable.widget_week_card_r24
            else -> R.drawable.widget_week_card_r28
        }
    }

    /**
     * 为任意小组件底卡 ImageView 绑定纯矢量 `<shape>` + 主题着色与不透明度（零 Bitmap 分配）。
     */
    fun applyCardBackground(
        views: RemoteViews,
        viewId: Int,
        style: WidgetStyleData,
        theme: ResolvedWidgetTheme,
    ) {
        if (style.backgroundOpacity > 0.01f) {
            views.setViewVisibility(viewId, View.VISIBLE)
            views.setImageViewResource(viewId, cardShapeDrawableRes(style.cornerRadius))
            views.setInt(viewId, "setColorFilter", theme.surfaceColor or 0xFF000000.toInt())
            views.setInt(viewId, "setImageAlpha", Color.alpha(theme.surfaceColor))
        } else {
            views.setViewVisibility(viewId, View.GONE)
            views.setImageViewResource(viewId, 0)
        }
    }
}
