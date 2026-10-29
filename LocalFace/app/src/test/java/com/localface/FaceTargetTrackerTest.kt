package com.localface

import org.junit.Assert.*
import org.junit.Test

class FaceTargetTrackerTest {
    private fun face(x: Float=100f,y: Float=100f,size: Float=100f,id: Int?=1)=FaceObservation(x,y,x+size,y+size,
        floatArrayOf(x+.3f*size,y+.35f*size,x+.7f*size,y+.35f*size,x+.5f*size,y+.55f*size,x+.35f*size,y+.75f*size,x+.65f*size,y+.75f*size),id)
    @Test fun duplicateBoxesDoNotLookLikeTwoPeople() {
        assertEquals(1,FaceTargetTracker.deduplicate(listOf(face(),face(102f,101f,98f,2))).size)
        assertNotNull(FaceTargetTracker.portrait(listOf(face(),face(102f,101f,98f,2))))
    }
    @Test fun videoContinuesWhenFalseFaceAppearsAfterFifteenFrames() {
        val tracker=FaceTargetTracker()
        for(i in 0 until 60) {
            val candidates=mutableListOf(face(100f+i*.3f))
            if(i>=15) candidates+=face(500f,50f,50f,9)
            val selected=tracker.select(candidates)
            assertNotNull("frame $i",selected);assertEquals(1,selected!!.trackingId)
        }
    }
    @Test fun ambiguitySkipsFrameAndRetainsOriginalTarget() {
        val tracker=FaceTargetTracker()
        assertNull(tracker.select(listOf(face(),face(400f,100f,100f,2))))
        assertNotNull(tracker.select(listOf(face())))
        assertNull(tracker.select(emptyList()))
        assertNotNull(tracker.select(listOf(face(101f))))
    }
    @Test fun doesNotJumpToDistantLargerFace() {
        val tracker=FaceTargetTracker();tracker.select(listOf(face()))
        assertNull(tracker.select(listOf(face(500f,500f,200f,8))))
        assertNotNull(tracker.select(listOf(face())))
    }
    @Test fun identityCanReacquireSubjectWithoutChoosingImpostor() {
        val tracker=FaceTargetTracker { if(it.trackingId==1) .8f else .1f }
        tracker.select(listOf(face()))
        val selected=tracker.select(listOf(face(500f,500f,100f,1),face(105f,100f,100f,2)))
        assertEquals(1,selected!!.trackingId)
    }
    @Test fun invalidLandmarksAreDiscardedRatherThanAbortingVideo() {
        val invalid=face().copy(points=FloatArray(10))
        assertTrue(FaceTargetTracker.deduplicate(listOf(invalid)).isEmpty())
        assertNotNull(FaceTargetTracker().select(listOf(invalid,face())))
    }
}
