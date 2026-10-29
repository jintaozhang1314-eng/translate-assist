package com.localface

import android.graphics.Bitmap
import android.media.*
import android.os.SystemClock
import java.io.File

class VideoChunkEncoder(private val checkpoint: ()->Unit) {
    fun encode(file: File,width: Int,height: Int,begin: Int,end: Int,fps: Int,frameAt: (Int)->Bitmap) {
        val encoder=MediaCodec.createEncoderByType("video/avc")
        var surface: android.view.Surface?=null;var renderer: CodecSurface?=null;var muxer: MediaMuxer?=null
        try {
            val format=MediaFormat.createVideoFormat("video/avc",width,height).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT,MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_BIT_RATE,2_500_000);setInteger(MediaFormat.KEY_FRAME_RATE,fps);setInteger(MediaFormat.KEY_I_FRAME_INTERVAL,1)
                setInteger(MediaFormat.KEY_MAX_B_FRAMES,0)
            }
            encoder.configure(format,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE)
            val input=encoder.createInputSurface();surface=input;encoder.start()
            val gl=CodecSurface(input,width,height);renderer=gl
            val output=MediaMuxer(file.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4);muxer=output
            val info=MediaCodec.BufferInfo();var track=-1;var started=false
            fun drain(eos: Boolean) {
                val until=SystemClock.elapsedRealtime()+15000
                while(true) {
                    checkpoint();val index=encoder.dequeueOutputBuffer(info,if(eos) 10000 else 0)
                    if(index==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) { check(!started);track=output.addTrack(encoder.outputFormat);output.start();started=true }
                    else if(index>=0) {
                        try {
                            if(info.size>0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG==0) {
                                check(started);val data=encoder.getOutputBuffer(index) ?: error("视频编码输出为空")
                                data.position(info.offset);data.limit(info.offset+info.size);output.writeSampleData(track,data,info)
                            }
                            if(info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0) return
                        } finally { encoder.releaseOutputBuffer(index,false) }
                    } else if(!eos) return
                    check(!eos || SystemClock.elapsedRealtime()<until) { "编码器结束超时，已完成分段可继续" }
                }
            }
            for(i in begin until end) {
                checkpoint();drain(false)
                val frame=frameAt(i)
                try { gl.draw(frame,(i-begin)*1_000_000_000L/fps);drain(false) } finally { frame.recycle() }
            }
            encoder.signalEndOfInputStream();drain(true);output.stop()
        } finally { renderer?.close();try { encoder.stop() } catch(_: Exception) {} finally { encoder.release() };surface?.release();muxer?.release() }
    }
}
