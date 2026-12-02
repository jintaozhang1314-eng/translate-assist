package com.weeklytask.weekly_task_assist

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

class MailJob : JobService() {
    private var engine: FlutterEngine? = null

    override fun onStartJob(params: JobParameters): Boolean {
        val worker = FlutterEngine(this)
        engine = worker
        MethodChannel(worker.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "finished") {
                result.notImplemented()
            } else {
                result.success(null)
                Handler(Looper.getMainLooper()).post {
                    if (engine === worker) {
                        stopWorker()
                        jobFinished(params, call.arguments != true)
                    }
                }
            }
        }
        val loader = FlutterInjector.instance().flutterLoader()
        worker.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "weeklyBackground")
        )
        return true
    }

    private fun stopWorker() {
        engine?.destroy()
        engine = null
    }

    override fun onStopJob(params: JobParameters): Boolean {
        stopWorker()
        return true
    }

    companion object {
        const val CHANNEL = "weekly_task/schedule"
        private const val JOB = 4802
        fun configure(context: Context, minutes: Int): Boolean {
            val scheduler = context.getSystemService(JobScheduler::class.java)
            if (minutes == 0) {
                scheduler.cancel(JOB)
                return true
            }
            require(minutes in listOf(15, 60, 360, 1440))
            val spec = JobInfo.Builder(JOB, ComponentName(context, MailJob::class.java))
                .setPeriodic(minutes * 60_000L)
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
                .setPersisted(true)
                .build()
            return scheduler.schedule(spec) == JobScheduler.RESULT_SUCCESS
        }
    }
}
