package com.localface

import ai.onnxruntime.OnnxTensor
import ai.onnxruntime.OrtEnvironment
import ai.onnxruntime.OrtSession
import android.content.Context
import android.graphics.*
import org.json.JSONObject
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import java.nio.channels.FileChannel
import java.security.MessageDigest

/** Bundled INSwapper + matching buffalo_l identity encoder. No cloud or portrait texture fallback. */
class NeuralFaceEngine(context: Context) : AutoCloseable {
    private val environment=OrtEnvironment.getEnvironment()
    private val buffers=mutableListOf<ByteBuffer>()
    private val sessions=mutableListOf<OrtSession>()
    private val encoder: OrtSession
    private val swapper: OrtSession
    private val projection: FloatArray
    init {
        try {
            val manifest=JSONObject(context.assets.open("models/manifest.json").bufferedReader().use { it.readText() })
            fun mapped(name: String): ByteBuffer {
                val expected=manifest.getJSONObject("files").getJSONObject(name).getString("sha256")
                val digest=MessageDigest.getInstance("SHA-256")
                context.assets.open("models/$name").use { input ->
                    val chunk=ByteArray(65536)
                    while(true) { val count=input.read(chunk); if(count<0) break; digest.update(chunk,0,count) }
                }
                check(digest.digest().joinToString("") { "%02x".format(it) }==expected) { "模型校验失败，请重新安装完整 APK" }
                val buffer=context.assets.openFd("models/$name").use { asset ->
                    asset.createInputStream().use { stream -> stream.channel.map(FileChannel.MapMode.READ_ONLY,asset.startOffset,asset.length) }
                }
                buffers+=buffer
                return buffer
            }
            fun session(name: String): OrtSession = OrtSession.SessionOptions().use { options ->
                options.setIntraOpNumThreads(2); options.setInterOpNumThreads(1)
                environment.createSession(mapped(name),options).also { sessions+=it }
            }
            encoder=session("identity-fp16.onnx")
            swapper=session("swapper-fp16.onnx")
            val bytes=mapped("emap.bin").order(ByteOrder.LITTLE_ENDIAN)
            check(bytes.remaining()==512*512*4) { "身份映射模型尺寸错误" }
            projection=FloatArray(512*512); bytes.asFloatBuffer().get(projection)
        } catch(t: Throwable) { sessions.forEach { it.close() }; throw t }
    }
    private fun crop(bitmap: Bitmap, points: FloatArray, size: Int): Pair<Bitmap,Matrix> {
        val transform=Matrix().apply { setValues(FaceMath.alignment(points,size)) }
        val aligned=Bitmap.createBitmap(size,size,Bitmap.Config.ARGB_8888)
        Canvas(aligned).drawBitmap(bitmap,transform,Paint(Paint.FILTER_BITMAP_FLAG))
        return aligned to transform
    }
    private fun input(bitmap: Bitmap, identity: Boolean): OnnxTensor {
        val size=bitmap.width; val plane=size*size
        val pixels=IntArray(plane); bitmap.getPixels(pixels,0,size,0,0,size,size)
        val data=FloatArray(plane*3)
        for(i in pixels.indices) {
            val rgb=intArrayOf(Color.red(pixels[i]),Color.green(pixels[i]),Color.blue(pixels[i]))
            for(c in 0..2) data[c*plane+i]=if(identity) (rgb[c]-127.5f)/127.5f else rgb[c]/255f
        }
        return OnnxTensor.createTensor(environment,FloatBuffer.wrap(data),longArrayOf(1,3,size.toLong(),size.toLong()))
    }
    fun identity(photo: Bitmap, points: FloatArray): FloatArray {
        val aligned=crop(photo,points,112).first
        try {
            input(aligned,true).use { tensor ->
                encoder.run(mapOf(encoder.inputNames.first() to tensor)).use { output ->
                    val embedding=FloatArray(512)
                    (output[0] as OnnxTensor).floatBuffer.get(embedding)
                    return FaceMath.project(embedding,projection)
                }
            }
        } finally { aligned.recycle() }
    }
    fun swap(frame: Bitmap, points: FloatArray, identity: FloatArray): Bitmap {
        val (aligned,transform)=crop(frame,points,128)
        var patch: Bitmap?=null
        try {
            val generated=FloatArray(3*128*128)
            input(aligned,false).use { image ->
                OnnxTensor.createTensor(environment,FloatBuffer.wrap(identity),longArrayOf(1,512)).use { latent ->
                    swapper.run(mapOf("target" to image,"source" to latent)).use { result ->
                        (result[0] as OnnxTensor).floatBuffer.get(generated)
                    }
                }
            }
            check(generated.all { it.isFinite() }) { "换脸模型输出无效" }
            val reference=IntArray(128*128); aligned.getPixels(reference,0,128,0,0,128,128)
            val offsets=FloatArray(3); var count=0
            for(y in 0 until 128) for(x in 0 until 128) if(FaceMath.feather(x,y,128)>.95f) {
                val i=y*128+x
                offsets[0]+=Color.red(reference[i])-generated[i]*255
                offsets[1]+=Color.green(reference[i])-generated[128*128+i]*255
                offsets[2]+=Color.blue(reference[i])-generated[2*128*128+i]*255
                count++
            }
            for(c in 0..2) offsets[c]=if(count>0) (offsets[c]/count).coerceIn(-25f,25f) else 0f
            val pixels=IntArray(128*128)
            for(y in 0 until 128) for(x in 0 until 128) {
                val i=y*128+x
                fun channel(c: Int)=(generated[c*128*128+i]*255+offsets[c]).toInt().coerceIn(0,255)
                pixels[i]=Color.argb((FaceMath.feather(x,y,128)*255).toInt(),channel(0),channel(1),channel(2))
            }
            patch=Bitmap.createBitmap(pixels,128,128,Bitmap.Config.ARGB_8888)
            val inverse=Matrix(); check(transform.invert(inverse)) { "人脸对齐失败" }
            val output=frame.copy(Bitmap.Config.ARGB_8888,true)
            Canvas(output).drawBitmap(patch,inverse,Paint(Paint.FILTER_BITMAP_FLAG))
            return output
        } finally { aligned.recycle(); patch?.recycle() }
    }
    override fun close() { sessions.asReversed().forEach { it.close() }; buffers.clear() }
}
