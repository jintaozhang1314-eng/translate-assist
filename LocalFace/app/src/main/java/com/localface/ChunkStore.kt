package com.localface

import android.content.Context
import android.util.AtomicFile
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

/** Only completed, checksummed 2-second chunks enter the durable checkpoint. */
class ChunkStore(context: Context,key: String,val totalFrames: Int,val fps: Int,val width: Int,val height: Int) {
    val directory=File(context.filesDir,"processing-job")
    private val metadata=AtomicFile(File(directory,"progress.json"))
    private var state: JSONObject
    init {
        // openRead also recovers AtomicFile's legacy .bak after interruption during a write.
        val previous=try { JSONObject(metadata.openRead().bufferedReader().use { it.readText() }) }
            catch(e: java.io.FileNotFoundException) {
                if(metadata.baseFile.exists() || File(metadata.baseFile.path+".bak").exists()) throw IllegalStateException("无法读取续处理记录",e)
                null
            } catch(e: Exception) { throw IllegalStateException("续处理记录损坏，请在页面清除进度后重试",e) }
        if(previous!=null && previous.optString("key")!=key) directory.deleteRecursively()
        directory.mkdirs()
        state=if(previous?.optString("key")==key) previous else JSONObject().put("key",key).put("frames",totalFrames).put("fps",fps).put("width",width).put("height",height).put("chunks",JSONArray())
        check(state.getInt("frames")==totalFrames && state.getInt("fps")==fps && state.getInt("width")==width && state.getInt("height")==height) { "续处理参数不一致，请清除进度" }
        var expected=0
        for(i in 0 until chunks.length()) {
            val item=chunks.getJSONObject(i);val file=chunk(i)
            check(item.getInt("start")==expected && item.getInt("end")==VideoPlan.chunkEnd(expected,totalFrames,fps)) { "续处理片段顺序错误" }
            check(file.exists() && hash(file)==item.getString("sha256")) { "续处理片段缺失或损坏，请清除进度" }
            expected=item.getInt("end")
        }
        write()
    }
    private val chunks get()=state.getJSONArray("chunks")
    val completedFrames get()=if(chunks.length()==0) 0 else chunks.getJSONObject(chunks.length()-1).getInt("end")
    val changedFrames get()=(0 until chunks.length()).sumOf { chunks.getJSONObject(it).getInt("changed") }
    val restoredFrames get()=(0 until chunks.length()).sumOf { chunks.getJSONObject(it).getInt("restored") }
    fun chunk(index: Int)=File(directory,"chunk-%05d.mp4".format(index))
    fun completedFiles()=(0 until chunks.length()).map { chunk(it) }
    fun temporary()=File(directory,"pending.mp4").also { it.delete() }
    fun commit(file: File,end: Int,changed: Int,restored: Int) {
        val start=completedFrames
        check(end==VideoPlan.chunkEnd(start,totalFrames,fps))
        val destination=chunk(chunks.length());destination.delete()
        check(file.renameTo(destination)) { "无法保存分段视频" }
        chunks.put(JSONObject().put("start",start).put("end",end).put("changed",changed).put("restored",restored).put("sha256",hash(destination)))
        write()
    }
    private fun write() {
        val output=metadata.startWrite()
        try { output.write(state.toString().toByteArray(Charsets.UTF_8));metadata.finishWrite(output) }
        catch(t: Throwable) { metadata.failWrite(output);throw t }
    }
    fun clear() { directory.deleteRecursively() }
    companion object {
        fun hash(file: File): String {
            val digest=MessageDigest.getInstance("SHA-256")
            file.inputStream().use { input -> val data=ByteArray(65536);while(true) { val n=input.read(data);if(n<0) break;digest.update(data,0,n) } }
            return digest.digest().joinToString("") { "%02x".format(it) }
        }
        fun hasProgress(context: Context)=File(context.filesDir,"processing-job/progress.json").exists() || File(context.filesDir,"processing-job/progress.json.bak").exists()
        fun clear(context: Context) { File(context.filesDir,"processing-job").deleteRecursively() }
    }
}
