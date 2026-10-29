package com.localface

import android.content.Context
import android.media.*
import android.net.Uri
import java.io.File
import java.nio.ByteBuffer

/** Concatenate identical video chunks and optionally remux original AAC with its timestamps. */
class VideoAssembler(private val context: Context,private val checkpoint: ()->Unit) {
    fun audioFormat(video: Uri,keepAudio: Boolean): MediaFormat? {
        if(!keepAudio) return null
        val extractor=MediaExtractor()
        try {
            extractor.setDataSource(context,video,null)
            for(i in 0 until extractor.trackCount) {
                val format=extractor.getTrackFormat(i);val mime=format.getString(MediaFormat.KEY_MIME) ?: continue
                if(mime.startsWith("audio/")) {
                    check(mime=="audio/mp4a-latm") { "原音为 $mime，暂不支持直接保留；请关闭保留原音后重试" }
                    return format
                }
            }
            return null
        } finally { extractor.release() }
    }
    fun assemble(files: List<File>,video: Uri,output: File,fps: Int,totalFrames: Int,keepAudio: Boolean) {
        require(files.isNotEmpty())
        val first=MediaExtractor();val videoFormat: MediaFormat
        try { first.setDataSource(files.first().path);videoFormat=first.getTrackFormat(0) } finally { first.release() }
        val audio=audioFormat(video,keepAudio)
        val muxer=MediaMuxer(output.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        val buffer=ByteBuffer.allocateDirect(8*1024*1024);val info=MediaCodec.BufferInfo()
        try {
            val videoTrack=muxer.addTrack(videoFormat);val audioTrack=audio?.let { muxer.addTrack(it) }
            muxer.start();var lastVideoTime=-1L
            files.forEachIndexed { index,file ->
                checkpoint();val extractor=MediaExtractor()
                try {
                    extractor.setDataSource(file.path);extractor.selectTrack(0)
                    val format=extractor.getTrackFormat(0)
                    for(name in listOf("csd-0","csd-1")) {
                        val a=videoFormat.getByteBuffer(name);val b=format.getByteBuffer(name)
                        check(a==null && b==null || a!=null && b!=null && a.duplicate()==b.duplicate()) { "视频分段编码参数不一致，无法无损合并" }
                    }
                    val base=VideoPlan.timeUs(index*VideoPlan.chunkFrames(fps),fps)
                    while(true) {
                        checkpoint();buffer.clear();val n=extractor.readSampleData(buffer,0);if(n<0) break
                        val time=base+extractor.sampleTime
                        check(time>lastVideoTime) { "视频时间戳不连续" };lastVideoTime=time
                        info.set(0,n,time,if(extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC!=0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        buffer.position(0);buffer.limit(n);muxer.writeSampleData(videoTrack,buffer,info);extractor.advance()
                    }
                } finally { extractor.release() }
            }
            if(audioTrack!=null) {
                val extractor=MediaExtractor()
                try {
                    extractor.setDataSource(context,video,null)
                    val track=(0 until extractor.trackCount).first { extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)=="audio/mp4a-latm" }
                    extractor.selectTrack(track)
                    val until=VideoPlan.timeUs(totalFrames,fps)
                    while(true) {
                        checkpoint();val time=extractor.sampleTime
                        if(time==-1L || time>=until) break
                        if(time<0) { extractor.advance();continue } // Ignore AAC priming packets before the video timeline.
                        buffer.clear();val n=extractor.readSampleData(buffer,0);if(n<0) break
                        info.set(0,n,time,if(extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC!=0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
                        buffer.position(0);buffer.limit(n);muxer.writeSampleData(audioTrack,buffer,info);extractor.advance()
                    }
                } finally { extractor.release() }
            }
            muxer.stop()
        } finally { muxer.release() }
    }
}
