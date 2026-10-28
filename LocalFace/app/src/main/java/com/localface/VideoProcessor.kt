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

class VideoProcessor(private val context: Context, private val cancelled: () -> Boolean, private val progress: (String,Int) -> Unit) {
    private val deadline=SystemClock.elapsedRealtime()+2*60*60*1000
    private fun checkpoint() { if(cancelled() || Thread.currentThread().isInterrupted) throw InterruptedIOException("已取消")
        check(SystemClock.elapsedRealtime()<deadline) { "处理时间超过两小时，请改用更短的视频" } }
    private fun landmarks(face: Face): FloatArray {
        fun point(type: Int)=face.getLandmark(type)?.position ?: error("未检测到完整五官，请使用清晰正脸")
        val eyes=listOf(point(FaceLandmark.LEFT_EYE),point(FaceLandmark.RIGHT_EYE)).sortedBy { it.x }
        val mouth=listOf(point(FaceLandmark.MOUTH_LEFT),point(FaceLandmark.MOUTH_RIGHT)).sortedBy { it.x }
        val nose=point(FaceLandmark.NOSE_BASE)
        return floatArrayOf(eyes[0].x,eyes[0].y,eyes[1].x,eyes[1].y,nose.x,nose.y,mouth[0].x,mouth[0].y,mouth[1].x,mouth[1].y)
    }
    fun process(video: Uri, portrait: Uri): Uri {
        val file=File(context.cacheDir,"neural-${System.nanoTime()}.mp4")
        try { encode(video,portrait,file);checkpoint();return save(file) }
        finally { file.delete() }
    }
    private fun encode(video: Uri, portrait: Uri, file: File) {
        val detector=FaceDetection.getClient(FaceDetectorOptions.Builder().setPerformanceMode(FaceDetectorOptions.PERFORMANCE_MODE_ACCURATE).setLandmarkMode(FaceDetectorOptions.LANDMARK_MODE_ALL).build())
        val retriever=MediaMetadataRetriever()
        var codec: MediaCodec?=null;var surface: android.view.Surface?=null;var renderer: CodecSurface?=null;var muxer: MediaMuxer?=null
        var source: Bitmap?=null
        try {
            checkpoint();progress("检查照片和视频…",0)
            val portraitBitmap=ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver,portrait)) { decoder,info,_ ->
                decoder.allocator=ImageDecoder.ALLOCATOR_SOFTWARE
                val scale=minOf(1f,1600f/maxOf(info.size.width,info.size.height))
                decoder.setTargetSize((info.size.width*scale).toInt().coerceAtLeast(1),(info.size.height*scale).toInt().coerceAtLeast(1))
            }
            source=portraitBitmap
            fun detect(bitmap: Bitmap): Face? {
                checkpoint()
                val faces=Tasks.await(detector.process(InputImage.fromBitmap(bitmap,0)))
                check(faces.size<=1) { "仅支持单人照片或单人视频，请裁剪其他人脸后重试" }
                return faces.firstOrNull()
            }
            val sourceFace=detect(portraitBitmap) ?: error("照片中未检测到人脸")
            val sourcePoints=landmarks(sourceFace)
            retriever.setDataSource(context,video)
            val duration=retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: error("无法读取视频")
            require(duration in 1..30000) { "研究版仅支持 30 秒以内短视频，建议先测试 3–5 秒" }
            val first=retriever.getFrameAtTime(0,MediaMetadataRetriever.OPTION_CLOSEST) ?: error("视频无法解码")
            val scale=minOf(1f,1280f/maxOf(first.width,first.height),720f/minOf(first.width,first.height))
            val width=((first.width*scale).toInt()/2*2).coerceAtLeast(2)
            val height=((first.height*scale).toInt()/2*2).coerceAtLeast(2);first.recycle()
            progress("校验并载入本地 AI 模型…",0);checkpoint()
            NeuralFaceEngine(context).use { engine ->
                val identity=engine.identity(portraitBitmap,sourcePoints);portraitBitmap.recycle();source=null
                checkpoint()
                val encoder=MediaCodec.createEncoderByType("video/avc");codec=encoder
                val format=MediaFormat.createVideoFormat("video/avc",width,height).apply {
                    setInteger(MediaFormat.KEY_COLOR_FORMAT,MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                    setInteger(MediaFormat.KEY_BIT_RATE,2_500_000);setInteger(MediaFormat.KEY_FRAME_RATE,15);setInteger(MediaFormat.KEY_I_FRAME_INTERVAL,1)
                }
                encoder.configure(format,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE)
                val inputSurface=encoder.createInputSurface();surface=inputSurface
                encoder.start();val gl=CodecSurface(inputSurface,width,height);renderer=gl
                val output=MediaMuxer(file.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);muxer=output
                val info=MediaCodec.BufferInfo();var track=-1;var started=false
                fun drain(end: Boolean) {
                    val until=SystemClock.elapsedRealtime()+15000
                    while(true) {
                        checkpoint()
                        val index=encoder.dequeueOutputBuffer(info,if(end) 10000 else 0)
                        if(index==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                            check(!started);track=output.addTrack(encoder.outputFormat);output.start();started=true
                        } else if(index>=0) {
                            try {
                                if(info.size>0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG==0) {
                                    check(started)
                                    val buffer=encoder.getOutputBuffer(index) ?: error("视频编码输出为空")
                                    buffer.position(info.offset);buffer.limit(info.offset+info.size);output.writeSampleData(track,buffer,info)
                                }
                                if(info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0) return
                            } finally { encoder.releaseOutputBuffer(index,false) }
                        } else if(!end) return
                        check(!end || SystemClock.elapsedRealtime()<until) { "视频编码器未能结束，请换用兼容设备" }
                    }
                }
                val frameCount=(duration*15/1000).toInt().coerceAtLeast(1)
                var replaced=0;var previous: FloatArray?=null
                for(i in 0 until frameCount) {
                    checkpoint()
                    val raw=retriever.getScaledFrameAtTime(i*1_000_000L/15,MediaMetadataRetriever.OPTION_CLOSEST,width,height) ?: error("第 ${i+1} 帧解码失败")
                    var frame: Bitmap?=null;var swapped: Bitmap?=null
                    try {
                        val sized=Bitmap.createScaledBitmap(raw,width,height,true);frame=sized
                        val face=detect(sized)
                        val points=if(face==null) null else try { landmarks(face) } catch(_: IllegalStateException) { null }
                        val rendered=if(points!=null) {
                            val old=previous
                            val movement=if(old==null) Float.MAX_VALUE else (points.indices.sumOf { kotlin.math.abs(points[it]-old[it]).toDouble() }/10).toFloat()
                            val smoothed=if(old!=null && movement<width*.08f) FloatArray(10) { points[it]*.8f+old[it]*.2f } else points
                            previous=smoothed;checkpoint()
                            engine.swap(sized,smoothed,identity).also { swapped=it;replaced++ }
                        } else { previous=null;sized.copy(Bitmap.Config.ARGB_8888,true).also { swapped=it } }
                        Canvas(rendered).drawText("AI FACE SWAP · RESEARCH",12f,height-14f,Paint(Paint.ANTI_ALIAS_FLAG).apply {
                            color=Color.WHITE;textSize=(width/30f).coerceIn(12f,24f);setShadowLayer(2f,1f,1f,Color.BLACK)
                        })
                        gl.draw(rendered,i*1_000_000_000L/15);drain(false)
                        progress("神经换脸 ${i+1}/$frameCount 帧（已替换 $replaced 帧）",(i+1)*99/frameCount)
                    } finally { swapped?.recycle();if(frame!==raw) frame?.recycle();raw.recycle() }
                }
                check(replaced>0) { "视频中未检测到可对齐的清晰人脸，未生成换脸结果" }
                encoder.signalEndOfInputStream();drain(true);output.stop()
            }
        } finally {
            source?.recycle();detector.close();retriever.release()
            renderer?.close();try { codec?.stop() } catch(_: Exception) {} finally { codec?.release() }
            surface?.release();muxer?.release()
        }
    }
    private fun save(file: File): Uri {
        checkpoint();progress("保存到相册…",99)
        val resolver=context.contentResolver
        val values=ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME,"LocalFace-AI-${System.currentTimeMillis()}.mp4")
            put(MediaStore.Video.Media.MIME_TYPE,"video/mp4");put(MediaStore.Video.Media.RELATIVE_PATH,"Movies/LocalFace");put(MediaStore.Video.Media.IS_PENDING,1)
        }
        val uri=resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI,values) ?: error("无法创建输出视频")
        try {
            val stream=resolver.openOutputStream(uri) ?: error("无法写入视频")
            stream.use { output -> file.inputStream().use { it.copyTo(output) } }
            checkpoint();values.clear();values.put(MediaStore.Video.Media.IS_PENDING,0);resolver.update(uri,values,null,null)
            return uri
        } catch(t: Throwable) { resolver.delete(uri,null,null);throw t }
    }
}
