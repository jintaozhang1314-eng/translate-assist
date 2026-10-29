package com.localface

import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.*
import android.widget.Toast
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean

class ProcessingService : Service() {
    companion object {
        private val workerActive=AtomicBoolean(false)
        val isRunning get()=workerActive.get()
    }
    private val worker=Executors.newSingleThreadExecutor()
    private val cancelled=AtomicBoolean(false)
    private val token=UUID.randomUUID().toString()
    private var ownsWorker=false
    private var timedOut=false
    private var task: Future<*>?=null
    private var wakeLock: PowerManager.WakeLock?=null
    private val prefs by lazy { getSharedPreferences("job",MODE_PRIVATE) }
    private var lastNotification=0L
    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("processing","本地 AI 视频处理",NotificationManager.IMPORTANCE_LOW))
    }
    private fun notification(text: String,percent: Int): Notification {
        val open=PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val pause=PendingIntent.getService(this,1,Intent(this,ProcessingService::class.java).setAction("PAUSE"),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder=Notification.Builder(this,"processing").setSmallIcon(android.R.drawable.ic_menu_slideshow).setContentTitle("LocalFace · 换脸 / 修复 / 融合")
            .setContentText(text).setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .setProgress(100,percent,percent==0)
            .addAction(Notification.Action.Builder(null,"暂停并保留进度",pause).build())
        if(Build.VERSION.SDK_INT>=31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return builder.build()
    }
    private fun update(text: String,percent: Int,running: Boolean=true,result: Uri?=null) {
        if(prefs.getString("token",null)!=token) return
        prefs.edit().putBoolean("running",running).putString("status",text).putInt("progress",percent).also { if(result!=null) it.putString("output",result.toString()) }.apply()
        val now=SystemClock.elapsedRealtime()
        if(running && now-lastNotification>1000) { getSystemService(NotificationManager::class.java).notify(10,notification(text,percent));lastNotification=now }
    }
    override fun onStartCommand(intent: Intent?,flags: Int,startId: Int): Int {
        if(intent?.action in listOf("PAUSE","CANCEL")) {
            if(task==null) { stopSelf();return START_NOT_STICKY }
            cancelled.set(true);update("正在暂停，请等待当前推理返回；已完成分段会保留…",prefs.getInt("progress",0));return START_NOT_STICKY
        }
        if(task!=null) return START_REDELIVER_INTENT
        val video=intent?.getStringExtra("video")?.let(Uri::parse);val photo=intent?.getStringExtra("photo")?.let(Uri::parse)
        val options=try { ProcessingOptions.parse(intent?.getStringExtra("options")) } catch(_: Exception) { stopSelf();return START_NOT_STICKY }
        if(video==null || photo==null) { stopSelf();return START_NOT_STICKY }
        if(!workerActive.compareAndSet(false,true)) { Toast.makeText(this,"上一任务仍在释放模型，请稍后重试",Toast.LENGTH_LONG).show();stopSelf();return START_NOT_STICKY }
        ownsWorker=true;cancelled.set(false)
        prefs.edit().putString("token",token).putBoolean("running",true).putString("output",null).apply()
        try {
            val n=notification("准备模型和续处理记录…",0)
            if(Build.VERSION.SDK_INT>=35) startForeground(10,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING)
            else if(Build.VERSION.SDK_INT>=34) startForeground(10,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            else startForeground(10,n)
            wakeLock=getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"LocalFace:processing").apply { acquire(6*60*60*1000L) }
            update("准备素材…",0)
            task=worker.submit {
                try {
                    val result=VideoProcessor(this,options,{cancelled.get()}) { text,p -> update(text,p) }.process(video,photo)
                    val mode=if(options.preview) "3 秒预览完成" else "处理完成"
                    val sound=if(result.audio) "保留原音" else "无音轨"
                    update("$mode：${result.changed}/${result.total} 帧换脸，${result.restored} 帧修复，${result.total-result.changed} 帧保留原画面；$sound。已保存至 Movies/LocalFace",100,false,result.uri)
                } catch(_: OutOfMemoryError) {
                    update("内存不足；已保存分段保留。可关闭修复或融合后重新开始，改变参数会重建进度",prefs.getInt("progress",0),false)
                } catch(e: Exception) {
                    val message=when {
                        timedOut -> "系统后台处理时限已到；已保留分段，回到页面后继续"
                        e is ProcessingPaused -> e.message ?: "已保留进度，请继续"
                        cancelled.get() || e is java.io.InterruptedIOException || e is InterruptedException -> "已暂停；已完成分段保留，点击开始 / 继续即可恢复"
                        else -> "处理失败：${e.message ?: e.javaClass.simpleName}；已完成分段保留"
                    }
                    update(message,prefs.getInt("progress",0),false)
                } finally {
                    releaseWakeLock();workerActive.set(false);ownsWorker=false
                    stopForeground(STOP_FOREGROUND_REMOVE);stopSelf()
                }
            }
        } catch(e: Exception) {
            update("无法启动后台处理：${e.message}",0,false);releaseWakeLock();workerActive.set(false);ownsWorker=false;stopSelf()
        }
        // Persist the start intent in Android: after process reclamation, reopen the
        // same persisted document URIs and resume validated completed chunks.
        return START_REDELIVER_INTENT
    }
    override fun onTimeout(startId: Int,fgsType: Int) {
        timedOut=true;cancelled.set(true)
        update("系统后台时限已到，分段进度保留，请回到页面继续",prefs.getInt("progress",0),false);stopSelf()
    }
    override fun onDestroy() {
        cancelled.set(true);worker.shutdown();releaseWakeLock()
        if(task==null && ownsWorker) { workerActive.set(false);ownsWorker=false }
        if(prefs.getBoolean("running",false)) update("处理已中断，已完成分段可继续",prefs.getInt("progress",0),false)
        super.onDestroy()
    }
    @Synchronized private fun releaseWakeLock() { wakeLock?.let { if(it.isHeld) it.release() };wakeLock=null }
    override fun onBind(intent: Intent?)=null
}
