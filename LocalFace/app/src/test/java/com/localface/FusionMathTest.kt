package com.localface

import org.junit.Assert.*
import org.junit.Test

class FusionMathTest {
    @Test fun semanticMaskExcludesHairGlassesAndBackground() {
        val size=64;val labels=IntArray(size*size) { 1 }
        for(y in 20..43) for(x in 20..43) labels[y*size+x]=17
        val mask=FusionMath.semanticMask(labels,size,2)
        assertEquals(0f,mask[32*size+32],1e-6f)
        assertTrue(mask[16*size+32]>.5f)
        assertEquals(0f,mask[0],1e-6f)
        for(label in listOf(0,6,7,14,17,18)) assertTrue(FusionMath.semanticMask(IntArray(64) { label },8,1).all { it==0f })
    }
    @Test fun maskRemainsBoundedAndFeathered() {
        val mask=FusionMath.semanticMask(IntArray(64*64) { 1 },64,6)
        assertTrue(mask.all { it in 0f..1f });assertTrue(mask.any { it>.01f && it<.99f });assertTrue(mask[32*64+32]>.9f)
    }
    @Test fun similarityRejectsZeroVectors() {
        assertEquals(-1f,FusionMath.cosine(FloatArray(512),FloatArray(512)),0f)
        assertEquals(1f,FusionMath.cosine(floatArrayOf(1f,2f),floatArrayOf(2f,4f)),1e-6f)
    }
    @Test fun ffhqAlignmentUsesFaceRestorationTemplate() {
        val points=floatArrayOf(.37691676f,.46864664f,.62285697f,.46912813f,.50123859f,.61331904f,.39308822f,.72541100f,.61150205f,.72490465f).map { it*512 }.toFloatArray()
        val m=FaceMath.alignment(points,512)
        assertEquals(1f,m[0],1e-5f);assertEquals(0f,m[2],1e-4f);assertEquals(0f,m[5],1e-4f)
    }
}
