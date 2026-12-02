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
    private val engines = mutableMapOf<Int, FlutterEngine>()

    override fun onStartJob(params: JobParameters): Boolean {
        val worker = FlutterEngine(this)
        engines[params.jobId] = worker
        MethodChannel(worker.dartExecutor.binaryMessenger, Arrivals.CHANNEL).setMethodCallHandler { call,result ->
            if(call.method == "arrival") {Arrivals.receive(this,null,call);result.success(null)} else result.notImplemented()
        }
        MethodChannel(worker.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if(call.method == "historyEligible") {
                result.success(historyEligible(this,params.jobId==HISTORY))
            } else if (call.method != "finished") {
                result.notImplemented()
            } else {
                result.success(null)
                Handler(Looper.getMainLooper()).post {
                    if (engines[params.jobId] === worker) {
                        engines.remove(params.jobId)?.destroy()
                        jobFinished(params, call.arguments != true)
                    }
                }
            }
        }
        val loader = FlutterInjector.instance().flutterLoader()
        worker.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), if(params.jobId==HISTORY) "weeklyHistory" else "weeklyBackground")
        )
        return true
    }

    override fun onStopJob(params: JobParameters): Boolean {
        engines.remove(params.jobId)?.destroy()
        return true
    }

    companion object {
        const val CHANNEL = "weekly_task/schedule"
        private const val HISTORY = 4803
        fun historyEligible(context: Context,foregroundOrIdle:Boolean):Boolean {
            val net=context.getSystemService(android.net.ConnectivityManager::class.java)
            val wifi=net.getNetworkCapabilities(net.activeNetwork)?.hasTransport(android.net.NetworkCapabilities.TRANSPORT_WIFI)==true
            val charging=context.getSystemService(android.os.BatteryManager::class.java).isCharging
            return wifi && charging && (foregroundOrIdle || context.getSystemService(android.os.PowerManager::class.java).isDeviceIdleMode)
        }
        fun queueHistory(context:Context):Boolean {
            val spec=JobInfo.Builder(HISTORY,ComponentName(context,MailJob::class.java))
                .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).setRequiresCharging(true).setRequiresDeviceIdle(true).setPersisted(true).build()
            return context.getSystemService(JobScheduler::class.java).schedule(spec)==JobScheduler.RESULT_SUCCESS
        }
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
