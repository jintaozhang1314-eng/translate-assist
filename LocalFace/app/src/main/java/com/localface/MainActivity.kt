package com.localface

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.*
import android.widget.*

class MainActivity : Activity() {
    private var video: Uri?=null
    private var photo: Uri?=null
    private lateinit var status: TextView
    private lateinit var selection: TextView
    private lateinit var start: Button
    private lateinit var open: Button
    private lateinit var pickVideo: Button
    private lateinit var pickPhoto: Button
    private val handler=Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("job",MODE_PRIVATE) }
    private val poll=object: Runnable {
        override fun run() {
            if(prefs.getBoolean("running",false) && !ProcessingService.isRunning)
                prefs.edit().putBoolean("running",false).putString("status","上次任务已中断，请重新开始").apply()
            val running=prefs.getBoolean("running",false)
            start.isEnabled=!running;pickPhoto.isEnabled=!running;pickVideo.isEnabled=!running
            status.text=prefs.getString("status","选择照片和视频后开始。建议先用 3–5 秒单人正脸视频测试。")
            open.isEnabled=!prefs.getString("output",null).isNullOrEmpty()
            handler.postDelayed(this,700)
        }
    }
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        video=state?.getString("video")?.let(Uri::parse);photo=state?.getString("photo")?.let(Uri::parse)
        val scroll=ScrollView(this);val box=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(32,32,32,32) }
        scroll.addView(box);setContentView(scroll)
        box.setOnApplyWindowInsetsListener { view,insets -> view.setPadding(32+insets.systemWindowInsetLeft,24+insets.systemWindowInsetTop,32+insets.systemWindowInsetRight,24+insets.systemWindowInsetBottom);insets }
        fun text(value: String)=TextView(this).apply { text=value;textSize=17f;setPadding(0,12,0,12);box.addView(this) }
        text("LocalFace · 本地 AI 换脸研究版").textSize=24f
        text("模型随 APK 安装，照片与视频不上传。替换五官身份，尽量保留视频姿态和表情；128×128 面部生成，输出最大 720p / 15fps / 30 秒，无音轨。")
        text("仅支持 64 位 ARM 手机，建议 Android 10+、8 GB 以上内存及至少 3 GB 空间。CPU 离线处理可能较慢并发热；侧脸、遮挡和快速运动效果有限，不能完整替换头型或头发。")
        text("模型限非商用研究使用。输出始终带 AI FACE SWAP 水印。")
        fun picker(label: String,type: String,code: Int): Button=Button(this).apply {
            text=label;setOnClickListener { startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                this.type=type;addCategory(Intent.CATEGORY_OPENABLE);addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            },code) };box.addView(this)
        }
        pickPhoto=picker("1. 选择一张清晰正脸照片","image/*",2)
        pickVideo=picker("2. 选择单人短视频","video/*",1)
        selection=text("");refreshSelection();status=text("")
        start=Button(this).apply { text="开始本地 AI 换脸";setOnClickListener {
            if(photo==null || video==null) { Toast.makeText(this@MainActivity,"请先选择照片和视频",Toast.LENGTH_LONG).show();return@setOnClickListener }
            AlertDialog.Builder(this@MainActivity).setTitle("开始研究试用处理？")
                .setMessage("处理完全在本机进行，可能较慢；输出无音轨并保留 AI 水印。效果需自行检查，可在通知中取消。模型仅限非商用研究。")
                .setNegativeButton("取消",null).setPositiveButton("开始") { _,_ ->
                    try {
                        startForegroundService(Intent(this@MainActivity,ProcessingService::class.java).putExtra("video",video.toString()).putExtra("photo",photo.toString()))
                        if(Build.VERSION.SDK_INT>=33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
                            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),1)
                    } catch(e: RuntimeException) { Toast.makeText(this@MainActivity,"无法启动处理：${e.message}",Toast.LENGTH_LONG).show() }
                }.show()
        };box.addView(this) }
        box.addView(Button(this).apply { text="取消处理";setOnClickListener {
            if(prefs.getBoolean("running",false)) startService(Intent(this@MainActivity,ProcessingService::class.java).setAction("CANCEL"))
        } })
        open=Button(this).apply { text="查看已保存视频";setOnClickListener {
            prefs.getString("output",null)?.let { value ->
                try { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(value),"video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)) }
                catch(_: RuntimeException) { Toast.makeText(this@MainActivity,"请在相册 Movies/LocalFace 中打开",Toast.LENGTH_LONG).show() }
            }
        };box.addView(this) }
    }
    private fun refreshSelection() { selection.text="照片：${if(photo!=null) "已选择" else "未选择"}；视频：${if(video!=null) "已选择" else "未选择"}" }
    override fun onActivityResult(request: Int,result: Int,data: Intent?) {
        super.onActivityResult(request,result,data)
        if(result!=RESULT_OK) return
        val uri=data?.data ?: return
        try { contentResolver.takePersistableUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch(_: SecurityException) {}
        if(request==1) video=uri else if(request==2) photo=uri
        refreshSelection()
    }
    override fun onSaveInstanceState(out: Bundle) { super.onSaveInstanceState(out);out.putString("video",video?.toString());out.putString("photo",photo?.toString()) }
    override fun onResume() { super.onResume();handler.post(poll) }
    override fun onPause() { handler.removeCallbacks(poll);super.onPause() }
}
