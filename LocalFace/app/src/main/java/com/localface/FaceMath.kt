package com.localface

import kotlin.math.sqrt

/** Five-point similarity transform and identity projection, also exercised on the host JVM. */
object FaceMath {
    private val template = floatArrayOf(38.2946f,51.6963f,73.5318f,51.5014f,56.0252f,71.7366f,41.5493f,92.3655f,70.7299f,92.2041f)
    fun alignment(points: FloatArray, size: Int): FloatArray {
        require(points.size == 10 && size in listOf(112,128,512) && points.all { it.isFinite() })
        val target=if(size==512) floatArrayOf(.37691676f,.46864664f,.62285697f,.46912813f,.50123859f,.61331904f,.39308822f,.72541100f,.61150205f,.72490465f).map { it*512 }.toFloatArray() else template.copyOf()
        if(size==128) for(i in 0..4) target[i*2]+=8f
        val x=(0..4).sumOf { points[it*2].toDouble() }/5
        val y=(0..4).sumOf { points[it*2+1].toDouble() }/5
        val u=(0..4).sumOf { target[it*2].toDouble() }/5
        val v=(0..4).sumOf { target[it*2+1].toDouble() }/5
        var denominator=0.0; var a=0.0; var b=0.0
        for(i in 0..4) {
            val dx=points[i*2]-x; val dy=points[i*2+1]-y
            val du=target[i*2]-u; val dv=target[i*2+1]-v
            denominator+=dx*dx+dy*dy; a+=dx*du+dy*dv; b+=dx*dv-dy*du
        }
        require(denominator>1e-6) { "人脸关键点无效" }
        a/=denominator; b/=denominator
        return floatArrayOf(a.toFloat(),(-b).toFloat(),(u-a*x+b*y).toFloat(),b.toFloat(),a.toFloat(),(v-b*x-a*y).toFloat(),0f,0f,1f)
    }
    fun normalize(values: FloatArray): FloatArray {
        val norm=sqrt(values.sumOf { it.toDouble()*it })
        require(norm>1e-10 && norm.isFinite()) { "人脸身份特征无效" }
        return FloatArray(values.size) { (values[it]/norm).toFloat() }
    }
    fun project(embedding: FloatArray, matrix: FloatArray): FloatArray {
        require(embedding.size==512 && matrix.size==512*512)
        val source=normalize(embedding)
        val result=FloatArray(512)
        for(row in 0 until 512) for(col in 0 until 512) result[col]+=source[row]*matrix[row*512+col]
        return normalize(result)
    }
    fun feather(x: Int,y: Int,size: Int): Float {
        val dx=(x-size*.5f)/(size*.44f); val dy=(y-size*.53f)/(size*.47f)
        val distance=sqrt(dx*dx+dy*dy)
        val t=((1f-distance)/.18f).coerceIn(0f,1f)
        return t*t*(3-2*t)
    }
}
