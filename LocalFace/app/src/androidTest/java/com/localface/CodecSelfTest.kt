package com.localface

import android.app.Activity
import android.app.Instrumentation
import android.content.ContextWrapper
import android.graphics.*
import android.media.*
import android.net.Uri
import android.os.Bundle
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Device-side codec/checkpoint checks with synthetic frames, not a neural-quality benchmark. */
class CodecSelfTest: Instrumentation() {
    override fun onCreate(arguments: Bundle?) { super.onCreate(arguments);start() }
    override fun onStart() {
        val root=File(targetContext.cacheDir,"codec-selftest").apply { mkdirs() }
        val report=JSONArray();var failures=0
        fun test(name: String,action: ()->Unit) {
            val status=Bundle().apply { putString("class","com.localface.CodecSelfTest");putString("test",name);putInt("numtests",3) }
            sendStatus(1,status)
            try { action();report.put(JSONObject().put("test",name).put("passed",true));sendStatus(0,status) }
            catch(t: Throwable) { failures++;status.putString("stack",t.stackTraceToString());report.put(JSONObject().put("test",name).put("passed",false).put("error",t.toString()));sendStatus(-2,status) }
        }
        val chunk=File(root,"base.mp4")
        test("egl_encode_and_five_minute_assembly") {
            VideoChunkEncoder {}.encode(chunk,160,120,0,10,5) {
                Bitmap.createBitmap(160,120,Bitmap.Config.ARGB_8888).also { bitmap ->
                    val canvas=Canvas(bitmap);val p=Paint()
                    p.color=Color.RED;canvas.drawRect(0f,0f,80f,60f,p)
                    p.color=Color.GREEN;canvas.drawRect(80f,0f,160f,60f,p)
                    p.color=Color.BLUE;canvas.drawRect(0f,60f,80f,120f,p)
                    p.color=Color.WHITE;canvas.drawRect(80f,60f,160f,120f,p)
                }
            }
            val longVideo=File(root,"five-minutes.mp4")
            VideoAssembler(targetContext) {}.assemble(List(150) { chunk },Uri.fromFile(chunk),longVideo,5,1500,false)
            val retriever=MediaMetadataRetriever()
            try {
                retriever.setDataSource(longVideo.path)
                val duration=retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)!!.toLong()
                check(duration in 299500..300500) { "duration=$duration" }
                for(time in listOf(0L,299_000_000L)) {
                    val frame=retriever.getFrameAtTime(time,MediaMetadataRetriever.OPTION_CLOSEST) ?: error("frame missing")
                    try { check(Color.red(frame.getPixel(20,20))>150);check(Color.blue(frame.getPixel(20,100))>150) { "EGL frame orientation changed" } }
                    finally { frame.recycle() }
                }
            } finally { retriever.release() }
            val extractor=MediaExtractor()
            try {
                extractor.setDataSource(longVideo.path);extractor.selectTrack(0)
                var count=0;var previous=-1L
                while(extractor.sampleTime>=0) { check(extractor.sampleTime>previous);previous=extractor.sampleTime;count++;extractor.advance() }
                check(count==1500) { "sample count=$count" }
            } finally { extractor.release() }
        }
        test("aac_audio_is_retained") {
            val audio=File(root,"audio.m4a")
            context.assets.open("audio.m4a").use { input -> audio.outputStream().use { input.copyTo(it) } }
            val combined=File(root,"with-audio.mp4")
            VideoAssembler(targetContext) {}.assemble(listOf(chunk),Uri.fromFile(audio),combined,5,10,true)
            val extractor=MediaExtractor()
            try {
                extractor.setDataSource(combined.path)
                check(extractor.trackCount==2)
                val track=(0 until extractor.trackCount).first { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)=="audio/mp4a-latm" }
                extractor.selectTrack(track);check(extractor.sampleTime>=0) { "Audio track has no samples" }
            } finally { extractor.release() }
        }
        test("checkpoint_resumes_and_rejects_corrupted_chunk") {
            val isolated=object: ContextWrapper(targetContext) { override fun getFilesDir()=File(root,"isolated-files").apply { mkdirs() } }
            ChunkStore.clear(isolated)
            val store=ChunkStore(isolated,"test-key",20,5,160,120)
            val pending=store.temporary();chunk.copyTo(pending,true);store.commit(pending,10,10,10)
            val metadata=File(isolated.filesDir,"processing-job/progress.json")
            check(metadata.renameTo(File(metadata.path+".bak"))) // Interrupted legacy AtomicFile write.
            val resumed=ChunkStore(isolated,"test-key",20,5,160,120)
            check(resumed.completedFrames==10 && resumed.changedFrames==10)
            chunk.copyTo(resumed.temporary(),true) // Simulate interruption before committing the next chunk.
            check(ChunkStore(isolated,"test-key",20,5,160,120).completedFrames==10)
            resumed.chunk(0).appendBytes(byteArrayOf(0))
            var rejected=false
            try { ChunkStore(isolated,"test-key",20,5,160,120) } catch(_: IllegalStateException) { rejected=true }
            check(rejected);ChunkStore.clear(isolated)
        }
        val result=JSONObject().put("tests",report).put("failures",failures).put("scope","Synthetic codec, 5-minute muxing, AAC and checkpoint only; no ARM64 or neural inference tested")
        File(targetContext.cacheDir,"codec-selftest-result.json").writeText(result.toString(2))
        finish(if(failures==0) Activity.RESULT_OK else Activity.RESULT_CANCELED,Bundle().apply { putString("stream",result.toString()) })
    }
}
