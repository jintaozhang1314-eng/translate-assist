package com.localface

import org.json.JSONObject

data class ProcessingOptions(val fps: Int=10,val restore: Boolean=true,val restoreStrength: Float=.5f,val semanticBlend: Boolean=true,val keepAudio: Boolean=true,val feather: Int=6,val preview: Boolean=false) {
    init { require(fps in listOf(5,10,15));require(restoreStrength.isFinite() && restoreStrength in 0f..1f);require(feather in 1..20) }
    fun json()=JSONObject().put("fps",fps).put("restore",restore).put("strength",restoreStrength.toDouble()).put("semanticBlend",semanticBlend).put("audio",keepAudio).put("feather",feather).put("preview",preview).toString()
    companion object { fun parse(value: String?): ProcessingOptions {
        if(value==null) return ProcessingOptions()
        val j=JSONObject(value)
        return ProcessingOptions(j.getInt("fps"),j.getBoolean("restore"),j.getDouble("strength").toFloat(),j.getBoolean("semanticBlend"),j.getBoolean("audio"),j.optInt("feather",6),j.optBoolean("preview",false))
    } }
}

object VideoPlan {
    const val MAX_DURATION_MS=300_000L
    const val CHUNK_SECONDS=2
    fun normalizedDuration(durationMs: Long): Long { require(durationMs in 1..(MAX_DURATION_MS+500)) { "支持 5 分钟以内视频，请先裁剪过长视频" };return minOf(durationMs,MAX_DURATION_MS) }
    fun frames(durationMs: Long,fps: Int): Int { require(durationMs in 1..MAX_DURATION_MS && fps in listOf(5,10,15));return ((durationMs*fps+999)/1000).toInt() }
    fun chunkFrames(fps: Int)=CHUNK_SECONDS*fps
    fun chunkEnd(start: Int,total: Int,fps: Int)=minOf(start+chunkFrames(fps),total)
    fun timeUs(frame: Int,fps: Int)=frame*1_000_000L/fps
}
