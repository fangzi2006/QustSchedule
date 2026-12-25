package com.fangzi.qustschedule.widget

import android.content.BroadcastReceiver
import com.fangzi.qustschedule.common.SingleThreadWorker

/**
 * 桌面小组件模块共用的后台单线程执行器。
 *
 * 所有广播接收（刷新、配置尺寸变化、开机/时区恢复）与 MethodChannel 快照写入都在此单线程
 * 串行执行：避免主线程读取 SharedPreferences 或绘制 Canvas/Bitmap 引发掉帧与 ANR，
 * 同时消除并发写快照与读取之间的竞态。
 */
internal object WidgetWorker {

    private val worker = SingleThreadWorker("qust-widget-worker", "WidgetWorker")

    fun execute(task: Runnable) {
        worker.execute(task)
    }

    fun runBroadcastAsync(
        receiver: BroadcastReceiver,
        tag: String,
        block: () -> Unit,
    ) {
        worker.runBroadcastAsync(receiver, tag, block)
    }
}
