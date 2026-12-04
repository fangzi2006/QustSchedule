package com.fangzi.qustschedule.export

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

internal object FileExportWorker {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "qust-file-export-worker")
    }

    fun execute(task: Runnable) {
        executor.execute(task)
    }
}

class FileExportBridge(
    private val activity: Activity,
    private val messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "qustschedule/file_export"
        const val REQUEST_CODE_CREATE_DOCUMENT = 4101
    }

    private data class PendingSave(
        val result: MethodChannel.Result,
        val content: String,
        val fallbackName: String,
    )

    private val appContext = activity.applicationContext
    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null
    private var pendingSave: PendingSave? = null

    @Volatile
    private var disposed = false

    fun attach() {
        disposed = false
        channel = MethodChannel(messenger, CHANNEL_NAME).also {
            it.setMethodCallHandler(this)
        }
    }

    fun dispose() {
        disposed = true
        pendingSave = null
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun postReply(block: () -> Unit) {
        mainHandler.post {
            if (!disposed) block()
        }
    }

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "saveTextFile") {
            result.notImplemented()
            return
        }
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType") ?: "application/json"
        val content = call.argument<String>("content")
        if (fileName.isNullOrBlank() || content == null) {
            result.error("INVALID_ARGS", "导出文件名或内容为空", null)
            return
        }
        if (pendingSave != null) {
            result.error("BUSY", "已有保存窗口正在进行中", null)
            return
        }

        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_TITLE, fileName)
        }
        pendingSave = PendingSave(result = result, content = content, fallbackName = fileName)
        try {
            activity.startActivityForResult(intent, REQUEST_CODE_CREATE_DOCUMENT)
        } catch (e: Exception) {
            pendingSave = null
            result.error("PICKER_UNAVAILABLE", "无法打开系统文件保存器: ${e.message}", null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE_CREATE_DOCUMENT) {
            return false
        }
        val pending = pendingSave ?: return true
        pendingSave = null

        val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (uri == null) {
            pending.result.success(null)
            return true
        }

        FileExportWorker.execute {
            if (disposed) return@execute
            try {
                val stream = try {
                    appContext.contentResolver.openOutputStream(uri, "wt")
                } catch (_: Exception) {
                    appContext.contentResolver.openOutputStream(uri)
                }
                if (stream == null) {
                    postReply {
                        pending.result.error("WRITE_FAILED", "无法打开目标文件写入流", null)
                    }
                    return@execute
                }
                stream.use { out ->
                    out.write(pending.content.toByteArray(Charsets.UTF_8))
                    out.flush()
                }
                val displayName = resolveDisplayName(uri) ?: pending.fallbackName
                postReply {
                    pending.result.success(displayName)
                }
            } catch (e: Exception) {
                postReply {
                    pending.result.error("WRITE_FAILED", "写入文件失败: ${e.message}", null)
                }
            }
        }
        return true
    }

    private fun resolveDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }
}
