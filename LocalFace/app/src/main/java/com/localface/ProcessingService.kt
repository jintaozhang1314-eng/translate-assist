package com.localface

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.*
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean

class ProcessingService : Service() {
    companion object { @Volatile var isRunning=false; private set }
    private val worker=Executors.newSingleThreadExecutor()
    private val cancelled=AtomicBoolean(false)
    private var task: Future<*>?=null
    private var wakeLock: PowerManager.WakeLock?=null
    private val prefs by lazy { getSharedPreferences("job",MODE_PRIVATE) }
    private var lastNotification=0L
    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("processing","本地 AI 视频处理",NotificationManager.IMPORTANCE_LOW))
    }
    private fun notification(text: String, percent: Int): Notification {
        val open=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val cancel=PendingIntent.getService(this,1,Intent(this,ProcessingService::class.java).setAction("CANCEL"),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return Notification.Builder(this,"processing").setSmallIcon(android.R.drawable.ic_menu_slideshow).setContentTitle("LocalFace · 本地神经换脸")
            .setContentText(text).setContentIntent(open).setOngoing(true).setProgress(100,percent,percent==0)
            .addAction(Notification.Action.Builder(null,"取消",cancel).build()).build()
    }
    private fun update(text: String, percent: Int, running: Boolean=true, result: Uri?=null) {
        prefs.edit().putBoolean("running",running).putString("status",text).putInt("progress",percent).putString("output",result?.toString()).apply()
        val now=SystemClock.elapsedRealtime()
        if(running && now-lastNotification>1000) { getSystemService(NotificationManager::class.java).notify(10,notification(text,percent));lastNotification=now }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if(intent?.action=="CANCEL") { cancelled.set(true);update("正在取消，请等待当前加载或推理结束…",0);return START_NOT_STICKY }
        if(task!=null) return START_NOT_STICKY
        val video=intent?.getStringExtra("video")?.let(Uri::parse)
        val photo=intent?.getStringExtra("photo")?.let(Uri::parse)
        if(video==null || photo==null) { stopSelf();return START_NOT_STICKY }
        val n=notification("准备本地模型…",0)
        if(Build.VERSION.SDK_INT>=35) startForeground(10,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
        else if(Build.VERSION.SDK_INT>=34) startForeground(10,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(10,n)
        isRunning=true;cancelled.set(false);update("准备本地模型…",0)
        wakeLock=getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"LocalFace:processing").apply { acquire(2*60*60*1000L) }
        task=worker.submit {
            try {
                val result=VideoProcessor(this,{cancelled.get()}) { text,p -> update(text,p) }.process(video,photo)
                update("完成，视频已保存至 Movies/LocalFace（无音轨）",100,false,result)
            } catch(_: OutOfMemoryError) {
                update("内存不足：建议至少 8 GB 内存的手机，关闭其他应用后重试",0,false)
            } catch(e: Exception) {
                update(if(cancelled.get() || e is java.io.InterruptedIOException || e is InterruptedException) "已取消，未保存新视频" else "处理失败：${e.message ?: e.javaClass.simpleName}",0,false)
            } finally {
                releaseWakeLock();isRunning=false
                stopForeground(STOP_FOREGROUND_REMOVE);stopSelf()
            }
        }
        return START_NOT_STICKY
    }
    override fun onTimeout(startId: Int, fgsType: Int) {
        cancelled.set(true);task?.cancel(true);update("系统处理时限已到，任务已停止",0,false);stopSelf()
    }
    override fun onDestroy() {
        cancelled.set(true);task?.cancel(true);worker.shutdownNow()
        releaseWakeLock();isRunning=false
        if(prefs.getBoolean("running",false)) update("任务已停止，请重新开始",0,false)
        super.onDestroy()
    }
    @Synchronized private fun releaseWakeLock() { wakeLock?.let { if(it.isHeld) it.release() };wakeLock=null }
    override fun onBind(intent: Intent?)=null
}
