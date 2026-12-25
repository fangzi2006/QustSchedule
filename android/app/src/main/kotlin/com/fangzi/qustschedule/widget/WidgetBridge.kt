package com.fangzi.qustschedule.widget

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.os.Build
import com.fangzi.qustschedule.common.BaseMethodBridge
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * `qustschedule/widget` 通道桥接：将快照写入与小组件重绘放到 [WidgetWorker] 后台单线程。
 */
class WidgetBridge(
    private val activity: Activity,
    messenger: BinaryMessenger,
) : BaseMethodBridge(activity, messenger, CHANNEL) {

    override fun attach() {
        super.attach()
        activeBridge = this
    }

    override fun dispose() {
        if (activeBridge === this) {
            activeBridge = null
        }
        super.dispose()
    }

    private fun sendPinnedCountsChanged(counts: Map<String, Int>) {
        postReply {
            try {
                channel.invokeMethod("onPinnedCountsChanged", counts)
            } catch (_: Throwable) {
                // 通道已关闭时静默忽略。
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "syncSnapshot" -> {
                val payload = call.argument<Any>("payload") as? String ?: ""
                WidgetWorker.execute {
                    try {
                        val previous = WidgetStore.loadSnapshot(appContext)
                        val saved = WidgetStore.saveSnapshot(appContext, payload)
                        if (saved != null) {
                            WidgetCoordinator.refreshChangedWidgets(appContext, previous, saved)
                        }
                        postReply { result.success(saved != null) }
                    } catch (t: Throwable) {
                        postReply { result.error("WIDGET_ERROR", t.message, null) }
                    }
                }
            }

            "clearSnapshot" -> {
                WidgetWorker.execute {
                    try {
                        WidgetStore.clear(appContext)
                        WidgetCoordinator.refreshAllWidgets(appContext)
                        postReply { result.success(null) }
                    } catch (t: Throwable) {
                        postReply { result.error("WIDGET_ERROR", t.message, null) }
                    }
                }
            }

            "requestPinWidget" -> {
                val kind = call.argument<Any>("kind") as? String ?: ""
                result.success(requestPin(kind))
            }

            "getPinnedCounts" -> {
                WidgetWorker.execute {
                    try {
                        val counts = WidgetCoordinator.getPinnedCounts(appContext)
                        postReply { result.success(counts) }
                    } catch (t: Throwable) {
                        postReply { result.error("WIDGET_ERROR", t.message, null) }
                    }
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun requestPin(kind: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val manager = AppWidgetManager.getInstance(activity) ?: return false
        if (!manager.isRequestPinAppWidgetSupported) return false
        val component = WidgetCoordinator.componentForKind(activity, kind) ?: return false
        val callback = WidgetCoordinator.createPinSuccessPendingIntent(activity)
        return try {
            manager.requestPinAppWidget(component, null, callback)
        } catch (_: Throwable) {
            false
        }
    }

    companion object {
        private const val CHANNEL = "qustschedule/widget"

        @Volatile
        private var activeBridge: WidgetBridge? = null

        internal fun hasActiveBridge(): Boolean = activeBridge != null

        internal fun dispatchPinnedCountsChanged(counts: Map<String, Int>) {
            activeBridge?.sendPinnedCountsChanged(counts)
        }
    }
}
