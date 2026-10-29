package com.localface

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.*
import android.text.InputType
import android.widget.*
import org.json.JSONObject
import java.util.concurrent.Executors

class PcActivity: Activity() {
    private val prefs by lazy { getSharedPreferences("pc",MODE_PRIVATE) }
    private val worker=Executors.newSingleThreadExecutor()
    private val handler=Handler(Looper.getMainLooper())
    private lateinit var address: EditText
    private lateinit var pin: EditText
    private lateinit var key: EditText
    private lateinit var status: TextView
    private lateinit var transfer: TextView
    private var busy=false
    private val poll=object: Runnable {
        override fun run() { refresh();handler.postDelayed(this,4000) }
    }
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        val scroll=ScrollView(this);val box=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(32,40,32,32) }
        scroll.addView(box);setContentView(scroll)
        box.setOnApplyWindowInsetsListener { view,insets -> view.setPadding(32,24+insets.systemWindowInsetTop,32,24+insets.systemWindowInsetBottom);insets }
        fun label(value: String)=TextView(this).apply { text=value;textSize=16f;setPadding(0,12,0,12);box.addView(this) }
        fun field(hint: String,name: String,secret: Boolean=false)=EditText(this).apply {
            this.hint=hint;setSingleLine();inputType=if(secret) InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD else InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            setText(prefs.getString(name,""));box.addView(this)
        }
        fun button(value: String,action: ()->Unit)=Button(this).apply { text=value;setOnClickListener { action() };box.addView(this) }
        label("自己的电脑 · GPU 处理").textSize=23f
        label("电脑先运行 desktop/start-windows.bat，手机连接同一局域网。仅向你配对的电脑发送素材；上传完成后手机可退出，电脑继续处理。电脑需要保持开机。")
        address=field("电脑地址：https://192.168.1.8:8765","address")
        pin=field("电脑显示的 Certificate SHA256（64 位）","pin")
        key=field("电脑显示的 Pairing key","key",true)
        label("证书指纹请对照电脑屏幕核对。不要公开配对密钥，也不要将电脑端口映射到公网。素材保留在电脑，直到手动删除任务。")
        button("保存配对并测试连接") {
            if(PcTransferService.active.get() || busy) { toast("请等待当前操作完成或先暂停传输");return@button }
            val a=address.text.toString().trim().trimEnd('/');val p=pin.text.toString().trim().lowercase().replace(":","");val k=key.text.toString().trim()
            if(!PcClient.validAddress(a) || !p.matches(Regex("[0-9a-f]{64}")) || k.length !in 32..128) { toast("请填写局域网 HTTPS 地址、完整指纹及配对密钥");return@button }
            val changed=a!=prefs.getString("address","") || p!=prefs.getString("pin","") || k!=prefs.getString("key","")
            if(changed && prefs.contains("job")) { toast("更换配对前，请先删除或解除当前电脑任务");return@button }
            prefs.edit().putString("address",a).putString("pin",p).putString("key",k).apply()
            network { client -> val health=client.json("/v1/health");"连接成功：${health.getString("provider")}；仅在此电脑处理" }
        }
        status=label("请先配对电脑")
        transfer=label("")
        button("上传素材并生成前 3 秒预览") { submit(true) }
        button("上传素材并完整处理 / 继续当前任务") { submit(false) }
        label("已有电脑任务时，上述按钮只继续原任务，保留原参数。预览完成后，请删除或解除旧任务，再上传完整视频。")
        button("刷新电脑进度") { refresh() }
        button("暂停手机上传 / 下载") { if(PcTransferService.active.get()) startService(Intent(this,PcTransferService::class.java).setAction("PAUSE")) }
        button("暂停电脑处理（保留分段）") { network { client -> val id=job();client.json("/v1/jobs/$id/pause","POST","{}".toByteArray());"已请求暂停电脑任务" } }
        button("下载成品到手机相册") { launchTransfer("DOWNLOAD") }
        button("打开已下载视频") {
            val output=prefs.getString("output",null)
            if(output==null) toast("请先下载结果") else try { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(output),"video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)) }
            catch(_: RuntimeException) { toast("请从相册 Movies/LocalFace 打开") }
        }
        button("删除电脑任务及素材") {
            if(PcTransferService.active.get() || busy) { toast("请先暂停传输并等待结束");return@button }
            AlertDialog.Builder(this).setMessage("删除电脑上的此任务、照片、视频、分段和成品？手机原素材与已下载成品保留。")
                .setNegativeButton("取消",null).setPositiveButton("删除") { _,_ -> network { client -> client.json("/v1/jobs/${job()}","DELETE");prefs.edit().remove("job").remove("photo").remove("video").apply();"电脑任务及素材已删除" } }.show()
        }
        button("解除任务关联（不删除电脑素材）") {
            if(PcTransferService.active.get() || busy) { toast("请先暂停传输并等待结束");return@button }
            AlertDialog.Builder(this).setMessage("解除后手机不能再操作此任务；电脑素材和运行任务仍保留。仅在配对丢失或电脑任务已不存在时使用，需在电脑 private/jobs 手动清理旧素材。")
                .setNegativeButton("取消",null).setPositiveButton("解除") { _,_ -> prefs.edit().remove("job").remove("photo").remove("video").apply();status.text="已解除手机关联，电脑文件未删除" }.show()
        }
    }
    private fun job()=prefs.getString("job",null) ?: error("尚未创建电脑任务")
    private fun toast(text: String)=Toast.makeText(this,text,Toast.LENGTH_LONG).show()
    private fun network(action: (PcClient)->String) {
        if(busy) return
        busy=true
        worker.submit {
            val message=try { action(PcClient(this)) } catch(e: Exception) { "连接 / 操作失败：${e.message}" }
            handler.post { if(!isDestroyed) { status.text=message;busy=false } }
        }
    }
    private fun refresh() {
        transfer.text=prefs.getString("transferStatus","")
        if(prefs.contains("job")) network { client -> val value=client.json("/v1/jobs/${job()}");"${value.getString("message")}\n进度 ${value.getInt("progress")}% · ${value.getString("state")}" }
    }
    private fun submit(preview: Boolean) {
        if(ProcessingService.isRunning) { toast("请先暂停手机本地处理");return }
        if(PcTransferService.active.get() || busy) { toast("请等待当前操作完成");return }
        if(!prefs.contains("job") && (intent.getStringExtra("video")==null || intent.getStringExtra("photo")==null)) { toast("请返回主页选择照片和视频，再进入电脑处理");return }
        AlertDialog.Builder(this).setTitle("发送至自己配对的电脑？")
            .setMessage("照片和视频将加密发送到已保存的电脑：${prefs.getString("address","未配对")}。已有任务继续原参数；完成后需手动下载和删除素材。")
            .setNegativeButton("取消",null).setPositiveButton("开始") { _,_ ->
                val options=JSONObject(intent.getStringExtra("options") ?: ProcessingOptions().json()).put("preview",preview)
                launchTransfer("UPLOAD",options.toString())
            }.show()
    }
    private fun launchTransfer(action: String,options: String?=null) {
        if(PcTransferService.active.get() || busy) { toast("已有传输或连接操作正在进行");return }
        try {
            PcClient(this) // Validate pairing before starting a service.
            startForegroundService(Intent(this,PcTransferService::class.java).setAction(action)
                .putExtra("photo",intent.getStringExtra("photo")).putExtra("video",intent.getStringExtra("video")).putExtra("options",options))
            if(Build.VERSION.SDK_INT>=33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=android.content.pm.PackageManager.PERMISSION_GRANTED)
                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),22)
        } catch(e: Exception) { toast(e.message ?: "无法启动传输") }
    }
    override fun onResume() { super.onResume();handler.post(poll) }
    override fun onPause() { handler.removeCallbacks(poll);super.onPause() }
    override fun onDestroy() { worker.shutdown();super.onDestroy() }
}
