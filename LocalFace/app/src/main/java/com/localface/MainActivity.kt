package com.localface

import android.app.Activity
import android.os.Bundle
import android.content.Intent
import android.net.Uri
import android.graphics.*
import android.media.*
import android.provider.MediaStore
import android.content.ContentValues
import android.widget.*
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.*
import com.google.android.gms.tasks.Tasks
import java.io.File
import java.nio.ByteBuffer

class MainActivity: Activity() {
 private var video: Uri?=null
 private var portrait: Uri?=null
 private lateinit var status: TextView
 private lateinit var start: Button
 private val worker=java.util.concurrent.Executors.newSingleThreadExecutor()
 override fun onCreate(state: Bundle?) { super.onCreate(state)
  val box=LinearLayout(this).apply { orientation=LinearLayout.VERTICAL; setPadding(32,48,32,32) }; setContentView(box)
  box.addView(TextView(this).apply { text="本地视频换脸 · 实验版\n选择清晰正脸照片和单人短视频。输出 15fps，最长 30 秒、最大 720p。处理期间请保持页面打开。" })
  fun pick(label:String, type:String, code:Int) { box.addView(Button(this).apply { text=label; setOnClickListener { startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply { this.type=type; addCategory(Intent.CATEGORY_OPENABLE) },code) } }) }
  pick("选择视频","video/*",1); pick("选择人脸照片","image/*",2)
  status=TextView(this); box.addView(status)
  start=Button(this).apply { text="开始处理并保存"; setOnClickListener {
   val v=video; val p=portrait
   if(v==null || p==null) { status.text="请先选择视频和照片"; return@setOnClickListener }
   isEnabled=false
   worker.execute { try { val file=process(v,p); save(file); file.delete(); runOnUiThread { status.text="完成，已保存到相册 Movies/LocalFace" } } catch(e:Exception) { runOnUiThread { status.text="处理失败：${e.message}" } }; runOnUiThread { isEnabled=true } }
  } }; box.addView(start)
 }
 override fun onActivityResult(request:Int,result:Int,data:Intent?) { super.onActivityResult(request,result,data); if(result==RESULT_OK) { if(request==1) video=data?.data else portrait=data?.data; status.text="视频：${video!=null}，照片：${portrait!=null}" } }
 private fun process(v:Uri,p:Uri):File {
  val detector=FaceDetection.getClient(FaceDetectorOptions.Builder().setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_ACCURATE).setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL).build())
  val retriever=MediaMetadataRetriever(); val codec=MediaCodec.createEncoderByType("video/avc")
  val file=File(cacheDir,"result-${System.nanoTime()}.mp4"); var mux:MediaMuxer?=null; var surface:android.view.Surface?=null
  try {
   val source=ImageDecoder.decodeBitmap(ImageDecoder.createSource(contentResolver,p)) { decoder,_,_-> decoder.allocator=ImageDecoder.ALLOCATOR_SOFTWARE; decoder.setTargetSampleSize(2) }
   fun detect(b:Bitmap)=Tasks.await(detector.process(InputImage.fromBitmap(b,0))).maxByOrNull { it.boundingBox.width()*it.boundingBox.height() }
   val sf=detect(source) ?: error("照片中未检测到人脸")
   fun anchors(f:Face):FloatArray? { val l=f.getLandmark(FaceLandmark.LEFT_EYE)?.position ?: return null; val r=f.getLandmark(FaceLandmark.RIGHT_EYE)?.position ?: return null; val m=f.getLandmark(FaceLandmark.MOUTH_BOTTOM)?.position ?: return null; return floatArrayOf(l.x,l.y,r.x,r.y,m.x,m.y) }
   val sa=anchors(sf) ?: error("照片需显示双眼和嘴部")
   val patch=Bitmap.createBitmap(source.width,source.height,Bitmap.Config.ARGB_8888)
   val maskCanvas=Canvas(patch); val rect=RectF(sf.boundingBox); rect.inset(rect.width()*.07f,rect.height()*.03f)
   val paint=Paint(3); maskCanvas.drawOval(rect,paint); paint.xfermode=PorterDuffXfermode(PorterDuff.Mode.SRC_IN); maskCanvas.drawBitmap(source,0f,0f,paint)
   retriever.setDataSource(this,v)
   val duration=(retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLong() ?: error("无法读取视频"))
   require(duration in 1..30000) { "实验版仅支持 30 秒以内视频" }
   val first=retriever.getFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST) ?: error("视频无法解码")
   val scale=minOf(1f,720f/maxOf(first.width,first.height)); val w=(first.width*scale).toInt()/2*2; val h=(first.height*scale).toInt()/2*2; first.recycle()
   val format=MediaFormat.createVideoFormat("video/avc",w,h).apply { setInteger(MediaFormat.KEY_COLOR_FORMAT,MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface); setInteger(MediaFormat.KEY_BIT_RATE,2500000); setInteger(MediaFormat.KEY_FRAME_RATE,15); setInteger(MediaFormat.KEY_I_FRAME_INTERVAL,1) }
   codec.configure(format,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE); surface=codec.createInputSurface(); codec.start()
   val output=MediaMuxer(file.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4); mux=output
   var track=-1; var outputFrame=0L; var started=false; val info=MediaCodec.BufferInfo()
   fun drain(end:Boolean) { while(true) { val index=codec.dequeueOutputBuffer(info,if(end) 10000 else 0)
    if(index==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) { track=output.addTrack(codec.outputFormat); output.start(); started=true }
    else if(index>=0) { val b=codec.getOutputBuffer(index)!!; if(info.size>0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG==0) { check(started); b.position(info.offset); b.limit(info.offset+info.size); info.presentationTimeUs=outputFrame++*1000000L/15; output.writeSampleData(track,b,info) }; val done=info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0; codec.releaseOutputBuffer(index,false); if(done) break }
    else if(!end) break
   } }
   val count=(duration*15/1000).toInt().coerceAtLeast(1)
   for(i in 0 until count) {
    val raw=retriever.getScaledFrameAtTime(i*1000000L/15,MediaMetadataRetriever.OPTION_CLOSEST,w,h) ?: error("第 $i 帧解码失败")
    val frame=Bitmap.createScaledBitmap(raw,w,h,true); val f=detect(frame); val canvas=surface.lockCanvas(null)
    try { canvas.drawColor(Color.BLACK); canvas.drawBitmap(frame,null,Rect(0,0,canvas.width,canvas.height),null)
     if(f!=null) { val dst=anchors(f); if(dst!=null) { val matrix=Matrix(); matrix.setPolyToPoly(sa,0,dst,0,3); canvas.drawBitmap(patch,matrix,Paint(3)) } }
     canvas.drawText("AI FACE SWAP",16f,h-20f,Paint(3).apply { color=Color.WHITE; textSize=20f })
    } finally { surface.unlockCanvasAndPost(canvas) }
    drain(false); if(frame!==raw) frame.recycle(); raw.recycle()
    runOnUiThread { status.text="处理中 ${(i+1)*100/count}%" }
   }
   codec.signalEndOfInputStream(); drain(true); output.stop()
   return file
  } finally { detector.close(); retriever.release(); try { codec.stop() } catch(_:Exception) {}; codec.release(); surface?.release(); mux?.release() }
 }
 private fun save(file:File) {
  val values=ContentValues().apply { put(MediaStore.Video.Media.DISPLAY_NAME,"LocalFace-${System.currentTimeMillis()}.mp4"); put(MediaStore.Video.Media.MIME_TYPE,"video/mp4"); if(android.os.Build.VERSION.SDK_INT>=29) { put(MediaStore.Video.Media.RELATIVE_PATH,"Movies/LocalFace"); put(MediaStore.Video.Media.IS_PENDING,1) } }
  if(android.os.Build.VERSION.SDK_INT<29) error("保存暂需 Android 10 或更高版本")
  val uri=contentResolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI,values) ?: error("无法创建视频")
  try { contentResolver.openOutputStream(uri)!!.use { out->file.inputStream().use { it.copyTo(out) } }; values.clear(); values.put(MediaStore.Video.Media.IS_PENDING,0); contentResolver.update(uri,values,null,null) } catch(e:Exception) { contentResolver.delete(uri,null,null); throw e }
 }
}
