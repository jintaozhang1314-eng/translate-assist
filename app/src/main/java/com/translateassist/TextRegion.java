package com.translateassist;

import java.util.*;

/** Immutable screen-coordinate snapshot; deliberately independent of Android node lifetimes. */
final class TextRegion {
    final String text;
    final int left, top, right, bottom;
    TextRegion(String text, int left, int top, int right, int bottom) {
        this.text=text; this.left=left; this.top=top; this.right=right; this.bottom=bottom;
    }
    int width() { return right-left; }
    int height() { return bottom-top; }
    long area() { return (long) width()*height(); }
    boolean overlaps(TextRegion other) {
        return left<other.right && right>other.left && top<other.bottom && bottom>other.top;
    }
    static boolean needsTranslation(String text) {
        String s=text.trim();
        if (s.length()<2 || !s.matches("(?s).*[A-Za-z]{2,}.*")) return false;
        if (s.codePoints().anyMatch(c -> Character.UnicodeScript.of(c)==Character.UnicodeScript.HAN)) return false;
        return !s.matches("(?i)^(?:https?://|www\\.).*|^[\\w.-]+\\.[a-z]{2,}(?:[/?:#].*)?$");
    }
    static List<TextRegion> select(List<TextRegion> candidates, int screenWidth, int screenHeight) {
        List<TextRegion> eligible=new ArrayList<>();
        for (TextRegion r:candidates) {
            if (!needsTranslation(r.text)) continue;
            TextRegion clipped=new TextRegion(r.text,Math.max(0,r.left),Math.max(0,r.top),Math.min(screenWidth,r.right),Math.min(screenHeight,r.bottom));
            // Never create a full-screen or large container-shaped translation window.
            if (clipped.width()<=0 || clipped.height()<=0 || clipped.area()>(long)screenWidth*screenHeight/3) continue;
            eligible.add(clipped);
        }
        // Prefer actual small text nodes over overlapping ancestor/container nodes.
        List<TextRegion> smallFirst=new ArrayList<>(eligible);
        smallFirst.sort(Comparator.comparingLong(TextRegion::area));
        List<TextRegion> nonOverlapping=new ArrayList<>();
        for (TextRegion r:smallFirst) {
            boolean overlap=false;
            for (TextRegion chosen:nonOverlapping) if (r.overlaps(chosen)) { overlap=true; break; }
            if (!overlap) nonOverlapping.add(r);
        }
        List<TextRegion> result=new ArrayList<>(); int length=0;
        for (TextRegion r:eligible) {
            if (nonOverlapping.contains(r) && result.size()<40 && length+r.text.length()<=12000) {
                result.add(r); length+=r.text.length();
            }
        }
        return result;
    }
}
