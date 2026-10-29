package com.localface

import kotlin.math.*

data class FaceObservation(val left: Float,val top: Float,val right: Float,val bottom: Float,val points: FloatArray,val trackingId: Int?=null) {
    val width get()=right-left
    val height get()=bottom-top
    val area get()=width*height
    fun overlap(other: FaceObservation): Float {
        val intersection=max(0f,min(right,other.right)-max(left,other.left))*max(0f,min(bottom,other.bottom)-max(top,other.top))
        return intersection/max(1f,area+other.area-intersection)
    }
    fun containedOverlap(other: FaceObservation): Float {
        val intersection=max(0f,min(right,other.right)-max(left,other.left))*max(0f,min(bottom,other.bottom)-max(top,other.top))
        return intersection/max(1f,min(area,other.area))
    }
    fun distance(other: FaceObservation): Float = hypot((left+right-other.left-other.right)/2,(top+bottom-other.top-other.bottom)/2)/max(1f,hypot(width,height))
    fun valid()=listOf(left,top,right,bottom).all { it.isFinite() } && width>=16 && height>=16 && points.size==10 && points.all { it.isFinite() } &&
        hypot(points[0]-points[2],points[1]-points[3])>=4 && (0..4).all { points[it*2] in (left-width*.3f)..(right+width*.3f) && points[it*2+1] in (top-height*.3f)..(bottom+height*.3f) }
}

/** Duplicate boxes are not people. Ambiguous detections skip a frame, never abort a video. */
class FaceTargetTracker(private val identityScore: ((FaceObservation)->Float?)?=null) {
    private var anchor: FaceObservation?=null
    private var misses=0
    companion object {
        fun deduplicate(faces: List<FaceObservation>): List<FaceObservation> {
            val result=mutableListOf<FaceObservation>()
            for(face in faces.filter { it.valid() }.sortedByDescending { it.area }) {
                if(result.none { face.overlap(it)>.6f || (face.containedOverlap(it)>.9f && face.distance(it)<.2f) }) result+=face
            }
            return result
        }
        fun portrait(faces: List<FaceObservation>): FaceObservation? {
            val valid=deduplicate(faces)
            return if(valid.size==1 || (valid.size>1 && valid[0].area>=valid[1].area*1.8f)) valid.first() else null
        }
    }
    fun select(faces: List<FaceObservation>): FaceObservation? {
        val valid=deduplicate(faces)
        val old=anchor
        if(old==null) {
            val initial=portrait(valid) ?: return null
            anchor=initial;misses=0;return initial
        }
        val ranked=valid.mapNotNull { face ->
            val ratio=face.area/old.area
            val nearby=ratio in .3f..3.2f && (face.overlap(old)>.08f || old.distance(face)<.65f)
            val checkIdentity=misses>0 || valid.size>1 || face.trackingId==null || face.trackingId!=old.trackingId || !nearby
            val similarity=if(checkIdentity) identityScore?.invoke(face) else null
            if(similarity!=null && (!similarity.isFinite() || similarity<.35f)) return@mapNotNull null
            if(!nearby && similarity==null) return@mapNotNull null
            val sameId=face.trackingId!=null && face.trackingId==old.trackingId
            val score=if(similarity!=null) .65f*similarity+.2f*face.overlap(old)+.15f*max(0f,1-old.distance(face))
                else .65f*face.overlap(old)+.25f*max(0f,1-old.distance(face))+(if(sameId) .1f else 0f)
            face to score
        }.sortedByDescending { it.second }
        if(ranked.isEmpty() || (ranked.size>1 && ranked[0].second-ranked[1].second<.06f)) { misses++;return null }
        val found=ranked[0].first
        val smooth=if(misses==0 && old.distance(found)<.2f) FloatArray(10) { found.points[it]*.8f+old.points[it]*.2f } else found.points.copyOf()
        val selected=found.copy(points=smooth)
        anchor=selected;misses=0
        return selected
    }
}
