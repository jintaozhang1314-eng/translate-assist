package com.translateassist;

import java.util.*;

/** Immutable screen-coordinate snapshot; deliberately independent of Android node lifetimes. */
final class TextRegion {
    final String text;
    final int left, top, right, bottom;
    final boolean textLeaf;
    final int nodeId, subtreeEnd;
    TextRegion(String text, int left, int top, int right, int bottom) {
        this(text,left,top,right,bottom,true,-1,-1);
    }
    TextRegion(String text, int left, int top, int right, int bottom, boolean textLeaf, int nodeId, int subtreeEnd) {
        this.text=text; this.left=left; this.top=top; this.right=right; this.bottom=bottom;
        this.textLeaf=textLeaf; this.nodeId=nodeId; this.subtreeEnd=subtreeEnd;
    }
    int width() { return right-left; }
    int height() { return bottom-top; }
    long area() { return (long) width()*height(); }
    boolean overlaps(TextRegion other) {
        return left<other.right && right>other.left && top<other.bottom && bottom>other.top;
    }
    boolean ancestorOf(TextRegion other) {
        return nodeId>=0 && other.nodeId>nodeId && other.nodeId<subtreeEnd;
    }
    static String readableText(CharSequence text, CharSequence description) {
        String value=text==null ? "" : text.toString().trim();
        return value.isEmpty() && description!=null ? description.toString().trim() : value;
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
            TextRegion clipped=new TextRegion(r.text,Math.max(0,r.left),Math.max(0,r.top),Math.min(screenWidth,r.right),Math.min(screenHeight,r.bottom),r.textLeaf,r.nodeId,r.subtreeEnd);
            // Never create a full-screen or large container-shaped translation window.
            if (clipped.width()<=0 || clipped.height()<=0 || clipped.area()>(long)screenWidth*screenHeight*3/4) continue;
            eligible.add(clipped);
        }
        // Prioritize semantic text leaves; geometric overlap alone does not imply duplication.
        List<TextRegion> prioritized=new ArrayList<>(eligible);
        prioritized.sort(Comparator.comparing((TextRegion r) -> !r.textLeaf).thenComparingLong(TextRegion::area));
        List<TextRegion> selected=new ArrayList<>(); int length=0;
        for (TextRegion r:prioritized) {
            boolean ancestor=false;
            for (TextRegion other:eligible) {
                if (r.ancestorOf(other) && r.overlaps(other)) { ancestor=true; break; }
            }
            if (ancestor) continue;
            if (selected.size()<80 && length+r.text.length()<=12000) {
                selected.add(r); length+=r.text.length();
            }
        }
        // Return reading order while retaining the priority used for the cap/length budget.
        List<TextRegion> result=new ArrayList<>();
        for (TextRegion r:eligible) if (selected.contains(r)) result.add(r);
        return result;
    }
}
