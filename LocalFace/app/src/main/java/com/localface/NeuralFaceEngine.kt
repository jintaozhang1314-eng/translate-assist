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
class NeuralFaceEngine(context: Context,private val options: ProcessingOptions=ProcessingOptions()) : AutoCloseable {
    private val environment=OrtEnvironment.getEnvironment()
    private val buffers=mutableListOf<ByteBuffer>()
    private val sessions=mutableListOf<OrtSession>()
    private val encoder: OrtSession
    private val swapper: OrtSession
    private val restorer: OrtSession?
    private val parser: OrtSession?
    private var previousMask: FloatArray?=null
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
                options.setCPUArenaAllocator(false) // Do not retain each network's peak activation arena across models.
                environment.createSession(mapped(name),options).also { sessions+=it }
            }
            encoder=session("identity-fp16.onnx")
            swapper=session("swapper-fp16.onnx")
            restorer=if(options.restore && options.restoreStrength>0) session("gfpgan_1.4.onnx") else null
            parser=if(options.semanticBlend) session("bisenet_resnet_34.onnx") else null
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
            val p=pixels[i]
            val r=Color.red(p).toFloat();val g=Color.green(p).toFloat();val b=Color.blue(p).toFloat()
            data[i]=if(identity) (r-127.5f)/127.5f else r/255f
            data[plane+i]=if(identity) (g-127.5f)/127.5f else g/255f
            data[2*plane+i]=if(identity) (b-127.5f)/127.5f else b/255f
        }
        return OnnxTensor.createTensor(environment,FloatBuffer.wrap(data),longArrayOf(1,3,size.toLong(),size.toLong()))
    }
    fun identity(photo: Bitmap,points: FloatArray)=FaceMath.project(embedding(photo,points),projection)
    fun embedding(photo: Bitmap, points: FloatArray): FloatArray {
        val aligned=crop(photo,points,112).first
        try {
            input(aligned,true).use { tensor ->
                encoder.run(mapOf(encoder.inputNames.first() to tensor)).use { output ->
                    val embedding=FloatArray(512)
                    (output[0] as OnnxTensor).floatBuffer.get(embedding)
                    return FaceMath.normalize(embedding)
                }
            }
        } finally { aligned.recycle() }
    }
    private fun swap128(frame: Bitmap, points: FloatArray, identity: FloatArray): Bitmap {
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
    data class Rendered(val bitmap: Bitmap,val changed: Boolean,val restored: Boolean)
    fun resetTemporal() { previousMask=null }
    private fun parseMask(reference: Bitmap): FloatArray {
        val size=512;val plane=size*size
        val pixels=IntArray(plane);reference.getPixels(pixels,0,size,0,0,size,size)
        val data=FloatArray(plane*3)
        for(i in pixels.indices) {
            data[i]=(Color.red(pixels[i])/255f-.485f)/.229f
            data[plane+i]=(Color.green(pixels[i])/255f-.456f)/.224f
            data[2*plane+i]=(Color.blue(pixels[i])/255f-.406f)/.225f
        }
        val labels=IntArray(plane);val best=FloatArray(plane) { Float.NEGATIVE_INFINITY }
        OnnxTensor.createTensor(environment,FloatBuffer.wrap(data),longArrayOf(1,3,512,512)).use { tensor ->
            parser!!.run(mapOf("input" to tensor)).use { output ->
                val logits=(output[0] as OnnxTensor).floatBuffer
                check(logits.remaining()==19*plane) { "人脸融合模型输出尺寸错误" }
                for(c in 0 until 19) for(i in 0 until plane) {
                    val value=logits.get()
                    if(value>best[i]) { best[i]=value;labels[i]=c }
                }
            }
        }
        return FusionMath.semanticMask(labels,size,options.feather)
    }
    fun swap(frame: Bitmap,points: FloatArray,identity: FloatArray): Rendered {
        if(parser==null && restorer==null) return Rendered(swap128(frame,points,identity),true,false)
        val (reference,transform)=crop(frame,points,512)
        var base: Bitmap?=null;var aligned: Bitmap?=null;var patch: Bitmap?=null
        try {
            var mask=if(parser!=null) parseMask(reference) else FloatArray(512*512) { FaceMath.feather(it%512,it/512,512) }
            if(mask.count { it>.5f }<512*512/50) { previousMask=null;return Rendered(frame.copy(Bitmap.Config.ARGB_8888,true),false,false) }
            previousMask?.let { old -> mask=FloatArray(mask.size) { mask[it]*.85f+old[it]*.15f } }
            previousMask=mask.copyOf()
            val generated=swap128(frame,points,identity);base=generated
            val cropped=crop(generated,points,512).first;aligned=cropped
            val plane=512*512;val pixels=IntArray(plane);val original=IntArray(plane)
            cropped.getPixels(pixels,0,512,0,0,512,512);reference.getPixels(original,0,512,0,0,512,512)
            val restored=if(restorer!=null) FloatArray(plane*3) else null
            if(restored!=null) input(cropped,true).use { tensor ->
                restorer!!.run(mapOf("input" to tensor)).use { output -> (output[0] as OnnxTensor).floatBuffer.get(restored) }
                check(restored.all { it.isFinite() }) { "人脸修复模型输出无效" }
            }
            val channels=FloatArray(plane*3);val shifts=FloatArray(3);var skin=0
            for(i in 0 until plane) {
                for(c in 0..2) {
                    val bits=16-c*8
                    val value=(pixels[i] shr bits) and 255
                    val target=(original[i] shr bits) and 255
                    val enhanced=if(restored!=null) ((restored[c*plane+i].coerceIn(-1f,1f)+1)*127.5f) else value.toFloat()
                    channels[c*plane+i]=value*(1-options.restoreStrength)+enhanced*options.restoreStrength
                    if(mask[i]>.85f) shifts[c]+=target-channels[c*plane+i]
                }
                if(mask[i]>.85f) skin++
            }
            for(c in 0..2) shifts[c]=if(skin>0) (shifts[c]/skin).coerceIn(-20f,20f) else 0f
            for(i in 0 until plane) pixels[i]=Color.argb((mask[i]*255).toInt().coerceIn(0,255),
                (channels[i]+shifts[0]).toInt().coerceIn(0,255),(channels[plane+i]+shifts[1]).toInt().coerceIn(0,255),(channels[2*plane+i]+shifts[2]).toInt().coerceIn(0,255))
            patch=Bitmap.createBitmap(pixels,512,512,Bitmap.Config.ARGB_8888)
            val inverse=Matrix();check(transform.invert(inverse))
            val output=frame.copy(Bitmap.Config.ARGB_8888,true)
            Canvas(output).drawBitmap(patch,inverse,Paint(Paint.FILTER_BITMAP_FLAG))
            return Rendered(output,true,restored!=null)
        } finally { reference.recycle();base?.recycle();aligned?.recycle();patch?.recycle() }
    }
    override fun close() { sessions.asReversed().forEach { it.close() }; buffers.clear() }
}
