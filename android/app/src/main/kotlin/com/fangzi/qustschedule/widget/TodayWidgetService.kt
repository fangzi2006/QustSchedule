package com.fangzi.qustschedule.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import com.fangzi.qustschedule.R

/**
 * Android 11 及以下系统的 ListView 适配器；Android 12+ 由 `TodayWidgetProvider` 使用
 * `RemoteCollectionItems` 原子内嵌列表直接驱动。
 */
class TodayWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory {
        val appWidgetId = intent.getIntExtra(
            AppWidgetManager.EXTRA_APPWIDGET_ID,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        )
        return TodayRemoteViewsFactory(applicationContext, appWidgetId)
    }
}

private class TodayRemoteViewsFactory(
    private val context: Context,
    private val appWidgetId: Int,
) : RemoteViewsService.RemoteViewsFactory {

    private data class RenderState(
        val items: List<TimelineItemData>,
        val style: WidgetStyleData,
        val theme: ResolvedWidgetTheme,
        val nowMs: Long,
        val isNarrow: Boolean,
    )

    @Volatile
    private var state: RenderState = RenderState(
        items = emptyList(),
        style = WidgetStyleData.defaultFor(KIND_TODAY),
        theme = WidgetThemeResolver.resolve(context, WidgetStyleData.defaultFor(KIND_TODAY)),
        nowMs = 0L,
        isNarrow = false,
    )

    override fun onCreate() {}

    override fun onDataSetChanged() {
        val snapshot = WidgetStore.loadSnapshot(context)
        val style = snapshot?.styleOf(KIND_TODAY) ?: WidgetStyleData.defaultFor(KIND_TODAY)
        val theme = WidgetThemeResolver.resolve(context, style)
        val nowMs = System.currentTimeMillis()
        val widthDp = WidgetStore.loadTodayWidthDp(context, appWidgetId)
        val isNarrow = TodayItemViewBinder.isNarrowWidth(widthDp)
        val vm = WidgetContentResolver.resolveToday(snapshot, style, nowMs)
        state = RenderState(
            items = vm.items,
            style = style,
            theme = theme,
            nowMs = nowMs,
            isNarrow = isNarrow,
        )

        if (appWidgetId != AppWidgetManager.INVALID_APPWIDGET_ID) {
            val expectedSig = TodayWidgetProvider.headerSignature(vm, style)
            val renderedSig = WidgetStore.loadTodayHeaderSig(context, appWidgetId)
            if (expectedSig != renderedSig) {
                WidgetWorker.execute {
                    TodayWidgetProvider.updateWidgetById(
                        context,
                        appWidgetId,
                        notifyList = false,
                    )
                    WidgetCoordinator.syncAlarmState(context)
                }
            }
        }
    }

    override fun onDestroy() {
        state = state.copy(items = emptyList())
    }

    override fun getCount(): Int = state.items.size

    override fun getViewAt(position: Int): RemoteViews {
        val snap = state
        if (position !in snap.items.indices) {
            return RemoteViews(context.packageName, R.layout.widget_today_item)
        }
        return TodayItemViewBinder.buildItemView(
            context = context,
            item = snap.items[position],
            style = snap.style,
            theme = snap.theme,
            nowMs = snap.nowMs,
            isNarrow = snap.isNarrow,
            isLast = position == snap.items.lastIndex,
        )
    }

    override fun getLoadingView(): RemoteViews? = null

    override fun getViewTypeCount(): Int = 1

    override fun getItemId(position: Int): Long = position.toLong()

    override fun hasStableIds(): Boolean = false
}
