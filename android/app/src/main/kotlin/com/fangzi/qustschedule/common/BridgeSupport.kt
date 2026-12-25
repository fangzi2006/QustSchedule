package com.fangzi.qustschedule.common

import android.content.BroadcastReceiver
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * 独立命名的后台单线程串行执行器。
 *
 * 各子系统（提醒、桌面小组件、文件导出、更新安装）各自持有独立实例以维持线程隔离，
 * 同时复用统一的线程命名与 [BroadcastReceiver.goAsync] 兜底释放逻辑。
 */
internal class SingleThreadWorker(
    threadName: String,
    private val workerTag: String,
) {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, threadName)
    }

    fun execute(task: Runnable) {
        executor.execute(task)
    }

    /**
     * 在 [BroadcastReceiver.goAsync] 保护下将广播逻辑投递到后台线程，保证无论成功或异常
     * 都一定会释放 [BroadcastReceiver.PendingResult]。
     */
    fun runBroadcastAsync(
        receiver: BroadcastReceiver,
        tag: String,
        block: () -> Unit,
    ) {
        val pending = receiver.goAsync()
        try {
            executor.execute {
                try {
                    block()
                } catch (error: Throwable) {
                    Log.e(tag, "async broadcast failed", error)
                } finally {
                    pending.finish()
                }
            }
        } catch (error: Throwable) {
            Log.e(workerTag, "failed to enqueue broadcast task for $tag", error)
            pending.finish()
        }
    }
}

/**
 * Flutter [MethodChannel] 原生桥接基类：统一封装 [appContext]、通道挂载/解绑、
 * 销毁可见性标记 [disposed] 及主线程安全回复 [postReply]。
 */
abstract class BaseMethodBridge(
    context: Context,
    messenger: BinaryMessenger,
    channelName: String,
) : MethodChannel.MethodCallHandler {

    protected val appContext: Context = context.applicationContext
    protected val channel: MethodChannel = MethodChannel(messenger, channelName)
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    protected var disposed: Boolean = false
        private set

    open fun attach() {
        disposed = false
        channel.setMethodCallHandler(this)
    }

    open fun dispose() {
        disposed = true
        channel.setMethodCallHandler(null)
    }

    protected fun postReply(block: () -> Unit) {
        mainHandler.post {
            if (!disposed) block()
        }
    }
}
