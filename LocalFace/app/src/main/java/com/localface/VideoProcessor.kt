package com.localface

import android.content.ContentValues
import android.content.Context
import android.graphics.*
import android.media.*
import android.net.Uri
import android.os.SystemClock
import android.provider.MediaStore
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.face.*
import java.io.File
import java.io.InterruptedIOException
import java.security.MessageDigest

class ProcessingPaused(message: String): java.io.IOException(message)

class VideoProcessor(private val context: Context,private val options: ProcessingOptions,private val cancelled: ()->Boolean,private val progress: (String,Int)->Unit) {
    data class Result(val uri: Uri,val changed: Int,val restored: Int,val total: Int,val audio: Boolean)
    private val deadline=SystemClock.elapsedRealtime()+5*60*60*1000L+45*60*1000L
    private fun checkpoint() {
        if(cancelled() || Thread.currentThread().isInterrupted) throw InterruptedIOException("已暂停，已完成分段保留")
        if(SystemClock.elapsedRealtime()>deadline) throw ProcessingPaused("本次处理达到安全时限，已保留分段，请回到页面继续")
    }
    private fun landmarks(face: Face): FloatArray? {
        fun point(type: Int)=face.getLandmark(type)?.position
        val a=point(FaceLandmark.LEFT_EYE) ?: return null;val b=point(FaceLandmark.RIGHT_EYE) ?: return null
        val c=point(FaceLandmark.MOUTH_LEFT) ?: return null;val d=point(FaceLandmark.MOUTH_RIGHT) ?: return null
        val nose=point(FaceLandmark.NOSE_BASE) ?: return null
        val eyes=listOf(a,b).sortedBy { it.x };val mouth=listOf(c,d).sortedBy { it.x }
        return floatArrayOf(eyes[0].x,eyes[0].y,eyes[1].x,eyes[1].y,nose.x,nose.y,mouth[0].x,mouth[0].y,mouth[1].x,mouth[1].y)
    }
    private fun fingerprint(video: Uri,portrait: Uri): String {
        val digest=MessageDigest.getInstance("SHA-256")
        for(uri in listOf(video,portrait)) {
            digest.update(uri.toString().toByteArray())
            (context.contentResolver.openInputStream(uri) ?: error("无法读取素材")).use { input ->
                val buffer=ByteArray(65536)
                while(true) { checkpoint();val n=input.read(buffer);if(n<0) break;digest.update(buffer,0,n) }
            }
        }
        digest.update(options.json().toByteArray())
        context.assets.open("models/manifest.json").use { digest.update(it.readBytes()) }
        digest.update("localface-job-v3".toByteArray())
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
    fun process(video: Uri,portrait: Uri): Result {
        val detector=FaceDetection.getClient(FaceDetectorOptions.Builder().setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_ACCURATE)
            .setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL).enableTracking().build())
        val retriever=MediaMetadataRetriever();var source: Bitmap?=null
        val assembled=File(context.cacheDir,"assembled-${System.nanoTime()}.mp4")
        try {
            checkpoint();progress("检查视频、原音及续处理记录…",0)
            retriever.setDataSource(context,video)
            val reportedDuration=retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: error("无法读取视频")
            val duration=VideoPlan.normalizedDuration(reportedDuration)
            val count=VideoPlan.frames(if(options.preview) minOf(duration,3000L) else duration,options.fps)
            val assembler=VideoAssembler(context,::checkpoint);val audio=assembler.audioFormat(video,options.keepAudio)!=null
            val estimated=duration*2_700_000L/8000
            check(context.filesDir.usableSpace>=maxOf(256_000_000L,estimated*3+128_000_000L)) { "剩余空间不足，请至少空出约 ${(estimated*3+128_000_000L)/1_000_000} MB 后继续" }
            val first=retriever.getFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST) ?: error("视频无法解码")
            val scale=minOf(1f,1280f/maxOf(first.width,first.height),720f/minOf(first.width,first.height))
            val width=((first.width*scale).toInt()/2*2).coerceAtLeast(2);val height=((first.height*scale).toInt()/2*2).coerceAtLeast(2);first.recycle()
            val store=ChunkStore(context,fingerprint(video,portrait),count,options.fps,width,height)
            fun observations(bitmap: Bitmap): List<FaceObservation> {
                checkpoint()
                return Tasks.await(detector.process(InputImage.fromBitmap(bitmap,0))).mapNotNull { face ->
                    val points=landmarks(face) ?: return@mapNotNull null
                    val r=face.boundingBox
                    FaceObservation(r.left.toFloat(),r.top.toFloat(),r.right.toFloat(),r.bottom.toFloat(),points,face.trackingId)
                }
            }
            if(store.completedFrames<count) {
                val photo=ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver,portrait)) { decoder,info,_ ->
                    decoder.allocator=ImageDecoder.ALLOCATOR_SOFTWARE
                    val factor=minOf(1f,1600f/maxOf(info.size.width,info.size.height))
                    decoder.setTargetSize((info.size.width*factor).toInt().coerceAtLeast(1),(info.size.height*factor).toInt().coerceAtLeast(1))
                }
                source=photo
                val sourceFace=FaceTargetTracker.portrait(observations(photo)) ?: error("照片中未找到唯一清晰主体，请使用清晰正脸或裁剪其他人脸")
                progress("校验并载入换脸、修复与融合模型…",store.completedFrames*95/count)
                NeuralFaceEngine(context,options).use { engine ->
                    val identity=engine.identity(photo,sourceFace.points);photo.recycle();source=null
                    var referenceIdentity: FloatArray?=null;var frameForIdentity: Bitmap?=null
                    val tracker=FaceTargetTracker { candidate ->
                        val reference=referenceIdentity;val current=frameForIdentity
                        if(reference==null || current==null) null else FusionMath.cosine(reference,engine.embedding(current,candidate.points))
                    }
                    while(store.completedFrames<count) {
                        checkpoint()
                        val begin=store.completedFrames;val end=VideoPlan.chunkEnd(begin,count,options.fps);val pending=store.temporary()
                        var changed=0;var restored=0
                        try {
                            VideoChunkEncoder(::checkpoint).encode(pending,width,height,begin,end,options.fps) { i ->
                                checkpoint()
                                val raw=retriever.getScaledFrameAtTime(VideoPlan.timeUs(i,options.fps),MediaMetadataRetriever.OPTION_CLOSEST,width,height) ?: error("第 ${i+1} 帧解码失败；已完成分段可继续")
                                var sized: Bitmap?=null
                                try {
                                    val frame=Bitmap.createScaledBitmap(raw,width,height,true);sized=frame;frameForIdentity=frame
                                    val selected=tracker.select(observations(frame))
                                    val result=if(selected!=null) {
                                        if(referenceIdentity==null) referenceIdentity=engine.embedding(frame,selected.points)
                                        engine.swap(frame,selected.points,identity)
                                    } else { engine.resetTemporal();NeuralFaceEngine.Rendered(frame.copy(Bitmap.Config.ARGB_8888,true),false,false) }
                                    if(result.changed) changed++
                                    if(result.restored) restored++
                                    Canvas(result.bitmap).drawText("AI FACE SWAP · RESEARCH",12f,height-14f,Paint(Paint.ANTI_ALIAS_FLAG).apply {
                                        color=Color.WHITE;textSize=(width/30f).coerceIn(12f,24f);setShadowLayer(2f,1f,1f,Color.BLACK)
                                    })
                                    progress("${i+1}/$count 帧；已保存到 ${begin/options.fps} 秒；暂未替换 ${i+1-store.changedFrames-changed} 帧",(i+1)*95/count)
                                    result.bitmap
                                } finally { frameForIdentity=null;if(sized!==raw) sized?.recycle();raw.recycle() }
                            }
                            checkpoint();store.commit(pending,end,changed,restored)
                        } finally { pending.delete() }
                    }
                }
            }
            check(store.changedFrames>0) { "未找到可稳定跟踪的人脸，原帧已保留；请更换清晰单人视频或清除进度" }
            checkpoint();progress("合并分段与原音…",96)
            assembler.assemble(store.completedFiles(),video,assembled,options.fps,count,options.keepAudio)
            val uri=save(assembled);val result=Result(uri,store.changedFrames,store.restoredFrames,count,audio)
            store.clear();return result
        } finally { source?.recycle();detector.close();retriever.release();assembled.delete() }
    }
    private fun save(file: File): Uri {
        checkpoint();progress("保存到相册…",99)
        val resolver=context.contentResolver
        val values=ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME,"LocalFace-${if(options.preview) "Preview" else "AI"}-${System.currentTimeMillis()}.mp4");put(MediaStore.Video.Media.MIME_TYPE,"video/mp4")
            put(MediaStore.Video.Media.RELATIVE_PATH,"Movies/LocalFace");put(MediaStore.Video.Media.IS_PENDING,1)
        }
        val uri=resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI,values) ?: error("无法创建输出视频")
        try {
            (resolver.openOutputStream(uri) ?: error("无法写入视频")).use { output -> file.inputStream().use { it.copyTo(output) } }
            checkpoint();values.clear();values.put(MediaStore.Video.Media.IS_PENDING,0);resolver.update(uri,values,null,null);return uri
        } catch(t: Throwable) { resolver.delete(uri,null,null);throw t }
    }
}
