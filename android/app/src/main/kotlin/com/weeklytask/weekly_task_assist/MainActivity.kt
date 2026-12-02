package com.weeklytask.weekly_task_assist

import android.app.Activity
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var pendingExport: Pair<File, MethodChannel.Result>? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MailJob.CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method != "set") result.notImplemented()
                else if (MailJob.configure(this, call.arguments as Int)) result.success(null)
                else result.error("schedule_failed", "系统未能安排自动检索", null)
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "weekly_task/export")
            .setMethodCallHandler { call, result ->
                if (call.method != "save") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.arguments as? String
                val file = path?.let { File(it).canonicalFile }
                if (pendingExport != null || file == null || !file.isFile ||
                    !file.toPath().startsWith(filesDir.canonicalFile.toPath()) ||
                    !file.name.endsWith(".xlsx")) {
                    result.error("invalid_export", "无法导出所选文件", null)
                    return@setMethodCallHandler
                }
                pendingExport = file to result
                try {
                    startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                        putExtra(Intent.EXTRA_TITLE, file.name)
                    }, EXPORT_WORKBOOK)
                } catch (error: Exception) {
                    pendingExport = null
                    result.error("export_unavailable", "无法打开文件保存对话框", null)
                }
            }
    }

    @Deprecated("Required by FlutterActivity activity-result dispatch")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != EXPORT_WORKBOOK) return

        val (file, response) = pendingExport ?: return
        pendingExport = null
        val target = data?.data
        if (resultCode != Activity.RESULT_OK || target == null) {
            response.success(false)
            return
        }

        Thread {
            val saved = try {
                contentResolver.openOutputStream(target, "w")?.use { output ->
                    file.inputStream().use { input -> input.copyTo(output) }
                } != null
            } catch (error: Exception) {
                false
            }
            Handler(Looper.getMainLooper()).post {
                if (saved) response.success(true)
                else response.error("export_failed", "周表导出失败", null)
            }
        }.start()
    }

    private companion object {
        const val EXPORT_WORKBOOK = 4097
    }
}
