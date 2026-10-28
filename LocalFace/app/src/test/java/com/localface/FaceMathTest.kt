package com.localface

import org.junit.Assert.*
import org.junit.Test

class FaceMathTest {
    private val points=floatArrayOf(38.2946f,51.6963f,73.5318f,51.5014f,56.0252f,71.7366f,41.5493f,92.3655f,70.7299f,92.2041f)
    @Test fun identityAlignmentAnd128Offset() {
        val a=FaceMath.alignment(points,112);assertEquals(1f,a[0],1e-5f);assertEquals(0f,a[2],1e-4f)
        val b=FaceMath.alignment(points,128);assertEquals(8f,b[2],1e-4f);assertEquals(0f,b[5],1e-4f)
    }
    @Test fun recoversRotatedScaledTranslatedFace() {
        val altered=FloatArray(10)
        for(i in 0..4) { altered[i*2]=-2*points[i*2+1]+300;altered[i*2+1]=2*points[i*2]+50 }
        val m=FaceMath.alignment(altered,112)
        for(i in 0..4) {
            assertEquals(points[i*2],m[0]*altered[i*2]+m[1]*altered[i*2+1]+m[2],.001f)
            assertEquals(points[i*2+1],m[3]*altered[i*2]+m[4]*altered[i*2+1]+m[5],.001f)
        }
    }
    @Test fun identityProjectionUsesRowsThenRenormalizes() {
        val matrix=FloatArray(512*512);matrix[0*512+1]=2f;matrix[1*512+0]=3f
        val vector=FloatArray(512);vector[0]=1f
        val projected=FaceMath.project(vector,matrix);assertEquals(1f,projected[1],1e-6f);assertEquals(0f,projected[0],1e-6f)
    }
    @Test(expected=IllegalArgumentException::class) fun rejectsDegenerateLandmarks() { FaceMath.alignment(FloatArray(10),112) }
    @Test(expected=IllegalArgumentException::class) fun rejectsZeroIdentity() { FaceMath.normalize(FloatArray(512)) }
    @Test fun blendIsSoftAtEdgeAndOpaqueAtCenter() {
        assertEquals(0f,FaceMath.feather(0,0,128),1e-6f)
        assertEquals(1f,FaceMath.feather(64,68,128),1e-6f)
        assertTrue(FaceMath.feather(112,68,128) in .01f.. .99f)
    }
}
