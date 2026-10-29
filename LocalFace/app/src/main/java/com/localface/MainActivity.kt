package com.localface

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import android.os.*
import android.view.View
import android.widget.*

class MainActivity : Activity() {
    private var video: Uri?=null
    private var photo: Uri?=null
    private lateinit var status: TextView
    private lateinit var selection: TextView
    private lateinit var start: Button
    private lateinit var preview: Button
    private lateinit var clear: Button
    private lateinit var open: Button
    private lateinit var fps: Spinner
    private lateinit var restore: Switch
    private lateinit var semantic: Switch
    private lateinit var audio: Switch
    private lateinit var strength: SeekBar
    private lateinit var feather: SeekBar
    private val inputs=mutableListOf<View>()
    private val handler=Handler(Looper.getMainLooper())
    private val prefs by lazy { getSharedPreferences("job",MODE_PRIVATE) }
    private val ui by lazy { getSharedPreferences("ui",MODE_PRIVATE) }
    private val poll=object: Runnable {
        override fun run() {
            if(prefs.getBoolean("running",false) && !ProcessingService.isRunning)
                prefs.edit().putBoolean("running",false).putString("status","上次处理已中断，已完成分段保留，可继续").apply()
            val running=ProcessingService.isRunning || prefs.getBoolean("running",false)
            inputs.forEach { it.isEnabled=!running };start.isEnabled=!running;preview.isEnabled=!running
            clear.isEnabled=!running && ChunkStore.hasProgress(this@MainActivity)
            status.text=prefs.getString("status","请选择照片和视频，建议先运行前 3 秒预览。")
            open.isEnabled=!prefs.getString("output",null).isNullOrEmpty()
            handler.postDelayed(this,700)
        }
    }
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        video=(state?.getString("video") ?: ui.getString("video",null))?.let(Uri::parse)
        photo=(state?.getString("photo") ?: ui.getString("photo",null))?.let(Uri::parse)
        val selected=try { ProcessingOptions.parse(state?.getString("options") ?: ui.getString("options",null)) } catch(_: Exception) { ProcessingOptions() }
        val scroll=ScrollView(this);val box=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL;setPadding(32,32,32,32) }
        scroll.addView(box);setContentView(scroll)
        box.setOnApplyWindowInsetsListener { view,insets -> view.setPadding(32+insets.systemWindowInsetLeft,24+insets.systemWindowInsetTop,32+insets.systemWindowInsetRight,24+insets.systemWindowInsetBottom);insets }
        fun text(value: String)=TextView(this).apply { text=value;textSize=16f;setPadding(0,12,0,12);box.addView(this) }
        text("LocalFace · 换脸 / 人脸修复 / 融合").textSize=23f
        text("本机模式模型随 APK 安装；也可使用下方自己的电脑 GPU 处理。最长 5 分钟视频，输出最高 720p；建议先预览前 3 秒。")
        text("仅支持 ARM64、Android 10+。增强模式建议 12 GB 内存、至少 6 GB 空间；CPU 处理可能持续数小时并发热。每 2 秒输入视频保存进度，暂停后可继续；系统后台时限到达后需回到页面继续。")
        text("开始后可切换应用或锁屏，通知栏可查看进度和暂停。为减少系统中断，请在应用电池设置中允许后台运行 / 不限制，并允许通知；部分手机还需手动允许自启动。")
        box.addView(Button(this).apply { text="后台运行 / 电池设置";setOnClickListener {
            AlertDialog.Builder(this@MainActivity).setTitle("允许后台处理")
                .setMessage("在系统应用信息中打开电池 / 耗电管理，选择允许后台运行或不限制；同时允许通知。部分品牌需额外允许自启动。强制停止或系统处理时限仍会中断任务，可回来继续。")
                .setNegativeButton("关闭",null).setPositiveButton("打开应用设置") { _,_ ->
                    try { startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.parse("package:$packageName"))) }
                    catch(_: RuntimeException) { Toast.makeText(this@MainActivity,"请在系统设置中查找 LocalFace 的电池与通知权限",Toast.LENGTH_LONG).show() }
                }.show()
        } })
        text("模型含非商用研究限制。输出保留 AI 水印。修复模型可能改变细节，遮挡、跳切和快速运动仍可能失败；不稳定帧保留原画面。")
        fun picker(label: String,type: String,code: Int)=Button(this).apply {
            text=label;setOnClickListener { startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                this.type=type;addCategory(Intent.CATEGORY_OPENABLE);addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
            },code) };box.addView(this);inputs+=this
        }
        picker("1. 选择清晰主体照片","image/*",2);picker("2. 选择 5 分钟内视频","video/*",1)
        selection=text("");refreshSelection()
        text("输出帧率：较低帧率更省时，高帧率动作更连贯")
        fps=Spinner(this).apply {
            adapter=ArrayAdapter(this@MainActivity,android.R.layout.simple_spinner_dropdown_item,listOf("5 fps · 省时","10 fps · 均衡","15 fps · 连贯"))
            setSelection(listOf(5,10,15).indexOf(selected.fps));box.addView(this);inputs+=this
        }
        fun toggle(label: String,checked: Boolean)=Switch(this).apply { text=label;isChecked=checked;box.addView(this);inputs+=this }
        restore=toggle("GFPGAN 人脸修复（更慢，内存更高）",selected.restore)
        val strengthText=text("")
        strength=SeekBar(this).apply { max=100;progress=(selected.restoreStrength*100).toInt();box.addView(this);inputs+=this }
        fun seekLabel(bar: SeekBar,label: TextView,render: (Int)->String) {
            label.text=render(bar.progress)
            bar.setOnSeekBarChangeListener(object: SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(v: SeekBar?,value: Int,fromUser: Boolean) { label.text=render(value) }
                override fun onStartTrackingTouch(v: SeekBar?) {}
                override fun onStopTrackingTouch(v: SeekBar?) {}
            })
        }
        seekLabel(strength,strengthText) { "修复强度 $it%：过高可能改变五官，建议先用 50%" }
        semantic=toggle("BiSeNet 人脸分割融合（保留头发、眼镜等非面部区域）",selected.semanticBlend)
        val featherText=text("")
        feather=SeekBar(this).apply { max=19;progress=selected.feather-1;box.addView(this);inputs+=this }
        seekLabel(feather,featherText) { "融合柔和度 ${it+1}：越大边缘越柔和" }
        audio=toggle("保留原音（支持直接保留 AAC）",selected.keepAudio)
        text("若原视频音轨编码不受支持，将在处理前提示；可关闭原音重试。更换素材、预览模式或参数会重建当前进度。")
        box.addView(Button(this).apply { text="使用自己的电脑 GPU 处理（局域网）";setOnClickListener {
            startActivity(Intent(this@MainActivity,PcActivity::class.java).putExtra("photo",photo?.toString()).putExtra("video",video?.toString()).putExtra("options",options(false).json()))
        } })
        status=text("")
        preview=Button(this).apply { text="先生成前 3 秒预览";setOnClickListener { launch(true) };box.addView(this) }
        start=Button(this).apply { text="开始 / 继续完整处理";setOnClickListener { launch(false) };box.addView(this) }
        box.addView(Button(this).apply { text="暂停并保留已完成分段";setOnClickListener {
            if(ProcessingService.isRunning) startService(Intent(this@MainActivity,ProcessingService::class.java).setAction("PAUSE"))
        } })
        clear=Button(this).apply { text="清除本地处理进度";setOnClickListener {
            if(ProcessingService.isRunning) return@setOnClickListener
            AlertDialog.Builder(this@MainActivity).setMessage("删除已完成分段并重新开始？不会删除原素材或相册成品。")
                .setNegativeButton("取消",null).setPositiveButton("清除") { _,_ -> ChunkStore.clear(this@MainActivity);prefs.edit().putString("status","处理进度已清除").apply() }.show()
        };box.addView(this) }
        open=Button(this).apply { text="查看已保存视频 / 预览";setOnClickListener {
            prefs.getString("output",null)?.let { value ->
                try { startActivity(Intent(Intent.ACTION_VIEW).setDataAndType(Uri.parse(value),"video/mp4").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)) }
                catch(_: RuntimeException) { Toast.makeText(this@MainActivity,"请在相册 Movies/LocalFace 中打开",Toast.LENGTH_LONG).show() }
            }
        };box.addView(this) }
    }
    private fun options(preview: Boolean)=ProcessingOptions(listOf(5,10,15)[fps.selectedItemPosition.coerceIn(0,2)],restore.isChecked,strength.progress/100f,semantic.isChecked,audio.isChecked,feather.progress+1,preview)
    private fun launch(previewOnly: Boolean) {
        if(photo==null || video==null) { Toast.makeText(this,"请先选择照片和视频",Toast.LENGTH_LONG).show();return }
        if(ProcessingService.isRunning) return
        if(PcTransferService.active.get()) { Toast.makeText(this,"请等待电脑传输结束或先暂停",Toast.LENGTH_LONG).show();return }
        val settings=options(previewOnly)
        AlertDialog.Builder(this).setTitle(if(previewOnly) "生成 3 秒预览？" else "开始 / 继续本地处理？")
            .setMessage("处理可能较慢。相同素材和参数会从已完成分段继续；切换预览或修改参数会清除旧分段重新开始。模型限非商用研究，输出带 AI 水印。")
            .setNegativeButton("取消",null).setPositiveButton("开始") { _,_ ->
                ui.edit().putString("options",settings.json()).apply()
                try {
                    startForegroundService(Intent(this,ProcessingService::class.java).putExtra("video",video.toString()).putExtra("photo",photo.toString()).putExtra("options",settings.json()))
                    if(Build.VERSION.SDK_INT>=33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED)
                        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),1)
                } catch(e: RuntimeException) { Toast.makeText(this,"无法启动处理：${e.message}",Toast.LENGTH_LONG).show() }
            }.show()
    }
    private fun refreshSelection() { selection.text="照片：${if(photo!=null) "已选择" else "未选择"}；视频：${if(video!=null) "已选择" else "未选择"}" }
    override fun onActivityResult(request: Int,result: Int,data: Intent?) {
        super.onActivityResult(request,result,data)
        if(result!=RESULT_OK) return
        val uri=data?.data ?: return
        try { contentResolver.takePersistableUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION) } catch(_: SecurityException) {}
        if(request==1) video=uri else if(request==2) photo=uri
        ui.edit().putString("video",video?.toString()).putString("photo",photo?.toString()).apply();refreshSelection()
    }
    override fun onSaveInstanceState(out: Bundle) { super.onSaveInstanceState(out);out.putString("video",video?.toString());out.putString("photo",photo?.toString());out.putString("options",options(false).json()) }
    override fun onResume() { super.onResume();handler.post(poll) }
    override fun onPause() { handler.removeCallbacks(poll);super.onPause() }
}
