package com.localface

object FusionMath {
    private val facialLabels=setOf(1,2,3,4,5,10,11,12,13)
    fun semanticMask(labels: IntArray,size: Int,radius: Int): FloatArray {
        require(labels.size==size*size && size>2 && radius in 1..20)
        val binary=FloatArray(labels.size) { if(labels[it] in facialLabels) 1f else 0f }
        val eroded=FloatArray(labels.size)
        for(y in 1 until size-1) for(x in 1 until size-1) {
            var v=1f
            for(dy in -1..1) for(dx in -1..1) v=minOf(v,binary[(y+dy)*size+x+dx])
            eroded[y*size+x]=v
        }
        val soft=blur(blur(eroded,size,radius),size,radius)
        return FloatArray(soft.size) { i -> ((soft[i]-.15f)/.85f).coerceIn(0f,1f)*FaceMath.feather(i%size,i/size,size) }
    }
    private fun blur(input: FloatArray,size: Int,radius: Int): FloatArray {
        val horizontal=FloatArray(input.size);val output=FloatArray(input.size);val prefix=FloatArray(size+1)
        for(y in 0 until size) {
            prefix[0]=0f
            for(x in 0 until size) prefix[x+1]=prefix[x]+input[y*size+x]
            for(x in 0 until size) { val a=maxOf(0,x-radius);val b=minOf(size,x+radius+1);horizontal[y*size+x]=(prefix[b]-prefix[a])/(b-a) }
        }
        for(x in 0 until size) {
            prefix[0]=0f
            for(y in 0 until size) prefix[y+1]=prefix[y]+horizontal[y*size+x]
            for(y in 0 until size) { val a=maxOf(0,y-radius);val b=minOf(size,y+radius+1);output[y*size+x]=(prefix[b]-prefix[a])/(b-a) }
        }
        return output
    }
    fun cosine(a: FloatArray,b: FloatArray): Float {
        require(a.size==b.size)
        var dot=0.0;var aa=0.0;var bb=0.0
        for(i in a.indices) { dot+=a[i]*b[i];aa+=a[i]*a[i];bb+=b[i]*b[i] }
        return if(aa<=1e-12 || bb<=1e-12) -1f else (dot/kotlin.math.sqrt(aa*bb)).toFloat()
    }
}
