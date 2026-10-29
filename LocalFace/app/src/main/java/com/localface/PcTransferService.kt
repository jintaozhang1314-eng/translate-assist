package com.localface

import android.app.*
import android.content.ContentValues
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.*
import android.provider.MediaStore
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Transfers only; the PC job keeps running after this foreground service stops. */
class PcTransferService: Service() {
    companion object { val active=AtomicBoolean(false) }
    private val worker=Executors.newSingleThreadExecutor()
    private val cancel=AtomicBoolean(false)
    private val prefs by lazy { getSharedPreferences("pc",MODE_PRIVATE) }
    private var wake: PowerManager.WakeLock?=null
    override fun onCreate() {
        super.onCreate()
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("pc-transfer","电脑素材传输",NotificationManager.IMPORTANCE_LOW))
    }
    private fun notification(text: String): Notification {
        val open=PendingIntent.getActivity(this,20,Intent(this,PcActivity::class.java),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val pause=PendingIntent.getService(this,21,Intent(this,PcTransferService::class.java).setAction("PAUSE"),PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder=Notification.Builder(this,"pc-transfer").setSmallIcon(android.R.drawable.stat_sys_upload)
            .setContentTitle("LocalFace · 电脑加密传输").setContentText(text).setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null,"暂停传输",pause).build())
        if(Build.VERSION.SDK_INT>=31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return builder.build()
    }
    private fun status(text: String) {
        prefs.edit().putString("transferStatus",text).apply()
        getSystemService(NotificationManager::class.java).notify(20,notification(text))
    }
    private fun checkActive() { check(!cancel.get()) { "传输已暂停；已上传部分保留，可继续" } }
    override fun onStartCommand(intent: Intent?,flags: Int,startId: Int): Int {
        if(intent?.action=="PAUSE") { cancel.set(true);if(!active.get()) stopSelf();return START_NOT_STICKY }
        if(!active.compareAndSet(false,true)) return START_NOT_STICKY
        try {
            val n=notification("准备连接配对电脑…")
            if(Build.VERSION.SDK_INT>=34) startForeground(20,n,ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) else startForeground(20,n)
            wake=getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"LocalFace:pc-transfer").apply { acquire(60*60*1000L) }
            worker.submit {
                try {
                    val client=PcClient(this)
                    if(intent?.action=="DOWNLOAD") download(client) else submit(client,intent)
                } catch(e: Exception) { status("${e.message ?: "连接失败"}；可重试。电脑上的任务和已完成分段不受影响") }
                finally { active.set(false);releaseWake();stopForeground(STOP_FOREGROUND_REMOVE);stopSelf() }
            }
        } catch(e: Exception) { active.set(false);prefs.edit().putString("transferStatus","无法启动传输：${e.message}").apply();releaseWake();stopSelf() }
        return START_NOT_STICKY
    }
    private fun submit(client: PcClient,intent: Intent?) {
        var id=prefs.getString("job",null)
        val job=if(id==null) {
            val options=intent?.getStringExtra("options") ?: error("缺少处理参数")
            client.json("/v1/jobs","POST",options.toByteArray()).also {
                id=it.getString("id")
                prefs.edit().putString("job",id).putString("photo",intent.getStringExtra("photo")).putString("video",intent.getStringExtra("video")).apply()
            }
        } else client.json("/v1/jobs/$id")
        if(job.getString("state")=="done") { status("电脑任务已完成，请下载结果；新素材或完整处理请先删除旧任务");return }
        val body=org.json.JSONObject()
        if(job.getString("state")=="uploading") {
            for(kind in listOf("photo","video")) {
                val offset=client.json("/v1/jobs/$id").getJSONObject("offsets").getLong(kind)
                val uri=Uri.parse(prefs.getString(kind,null) ?: error("缺少素材，请删除任务后重新选择"))
                val digest=MessageDigest.getInstance("SHA-256")
                var position=0L
                contentResolver.openInputStream(uri)!!.use { input ->
                    val data=ByteArray(1024*1024)
                    while(true) {
                        checkActive()
                        // Fill blocks consistently even if a document provider returns short reads.
                        var n=0
                        while(n<data.size) { val read=input.read(data,n,data.size-n);if(read<0) break;if(read==0) continue;n+=read }
                        if(n==0) break
                        digest.update(data,0,n)
                        if(position+n>offset) {
                            val skip=(offset-position).coerceAtLeast(0).toInt()
                            val length=n-skip
                            if(skip>0) System.arraycopy(data,skip,data,0,length)
                            val uploaded=client.upload(id!!,kind,position+skip,data,length)
                            check(uploaded==position+n) { "电脑上传位置不一致，请重试" }
                            status("上传${if(kind=="photo") "照片" else "视频"}：${uploaded/1024/1024} MB；可暂停后继续")
                        }
                        position+=n
                    }
                }
                check(position>=offset) { "本地素材与电脑已上传内容不一致" }
                body.put(kind,digest.digest().joinToString("") { "%02x".format(it) })
            }
        }
        checkActive()
        client.json("/v1/jobs/$id/start","POST",body.toString().toByteArray())
        status("已提交电脑处理，可退出手机页面；稍后刷新查看结果")
    }
    private fun download(client: PcClient) {
        val id=prefs.getString("job",null) ?: error("没有电脑任务")
        val c=client.connection("/v1/jobs/$id/result","GET")
        var uri: Uri?=null
        try {
            if(c.responseCode !in 200..299) { client.response(c);error("结果尚未完成") }
            val values=ContentValues().apply {
                put(MediaStore.Video.Media.DISPLAY_NAME,"LocalFace-PC-${System.currentTimeMillis()}.mp4")
                put(MediaStore.Video.Media.MIME_TYPE,"video/mp4");put(MediaStore.Video.Media.RELATIVE_PATH,"Movies/LocalFace");put(MediaStore.Video.Media.IS_PENDING,1)
            }
            uri=contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI,values) ?: error("无法保存视频")
            c.inputStream.use { input -> contentResolver.openOutputStream(uri)!!.use { output ->
                val buffer=ByteArray(128*1024);var count=0L;var last=0L
                while(true) {
                    checkActive();val n=input.read(buffer);if(n<0) break
                    count+=n;check(count<=2_000_000_000L) { "结果文件超过 2GB" };output.write(buffer,0,n)
                    if(SystemClock.elapsedRealtime()-last>1000) { status("下载结果：${count/1024/1024} MB");last=SystemClock.elapsedRealtime() }
                }
                check(count>0) { "结果为空" }
                if(c.contentLengthLong>=0) check(count==c.contentLengthLong) { "下载不完整，请重试" }
            } }
            contentResolver.update(uri,ContentValues().apply { put(MediaStore.Video.Media.IS_PENDING,0) },null,null)
            prefs.edit().putString("output",uri.toString()).apply();status("已保存至相册 Movies/LocalFace；电脑素材仍保留，可手动删除")
            uri=null
        } finally { uri?.let { contentResolver.delete(it,null,null) };c.disconnect() }
    }
    override fun onTimeout(startId: Int,fgsType: Int) { cancel.set(true);stopSelf() }
    @Synchronized private fun releaseWake() { wake?.let { if(it.isHeld) it.release() };wake=null }
    override fun onDestroy() { cancel.set(true);worker.shutdown();releaseWake();super.onDestroy() }
    override fun onBind(intent: Intent?)=null
}
