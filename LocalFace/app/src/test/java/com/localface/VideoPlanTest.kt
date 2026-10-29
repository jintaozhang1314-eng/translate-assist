package com.localface

import org.junit.Assert.*
import org.junit.Test

class VideoPlanTest {
    @Test fun supportsFullFiveMinutesAtEveryFrameRate() {
        assertEquals(1500,VideoPlan.frames(300000,5));assertEquals(3000,VideoPlan.frames(300000,10));assertEquals(4500,VideoPlan.frames(300000,15))
    }
    @Test(expected=IllegalArgumentException::class) fun rejectsMoreThanFiveMinutes() { VideoPlan.frames(300001,10) }
    @Test fun acceptsFiveMinuteContainerRoundingWithoutProcessingBeyondFiveMinutes() { assertEquals(300000L,VideoPlan.normalizedDuration(300333)) }
    @Test(expected=IllegalArgumentException::class) fun rejectsClearlyOverlongInput() { VideoPlan.normalizedDuration(300501) }
    @Test fun chunkPlanCoversEveryFrameWithoutGapsOrAccumulatedTimestampDrift() {
        for(fps in listOf(5,10,15)) {
            val total=VideoPlan.frames(299951,fps);var start=0;var previous=-1L;var chunks=0
            while(start<total) {
                val end=VideoPlan.chunkEnd(start,total,fps)
                assertTrue(end>start);assertTrue(end-start<=VideoPlan.chunkFrames(fps))
                for(i in start until end) { val time=VideoPlan.timeUs(i,fps);assertTrue(time>previous);previous=time }
                start=end;chunks++
            }
            assertEquals(total,start);assertEquals(150,chunks)
        }
    }
    @Test fun optionRoundTripKeepsCheckpointSensitiveSettings() {
        val options=ProcessingOptions(5,true,.7f,true,false,12,true)
        assertEquals(options,ProcessingOptions.parse(options.json()))
    }
}
