package com.translateassist;

import java.util.*;
import org.junit.Test;
import static org.junit.Assert.*;

public class TextRegionTest {
    @Test public void filtersShortChineseUrlsAndNumbers() {
        for(String text:Arrays.asList("A","12","$25.00","中文 English","https://example.com","www.example.com","example.com/path","★"))
            assertFalse(text,TextRegion.needsTranslation(text));
        assertTrue(TextRegion.needsTranslation("View project $20"));
    }
    @Test public void keepsSameTextAtDistinctCoordinates() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Hello",0,10,100,30),new TextRegion("Hello",0,50,100,70)),1000,1000);
        assertEquals(2,r.size()); assertEquals(50,r.get(1).top);
    }
    @Test public void prefersSmallTextOverAncestorAndNeverOverlaps() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Hello world",0,0,200,100),new TextRegion("Hello",0,0,80,20),new TextRegion("world",0,30,80,50)),1000,1000);
        assertEquals(2,r.size()); assertFalse(r.get(0).overlaps(r.get(1)));
    }
    @Test public void skipsFullscreenAndEmptyOffscreenBoundsAndClipsEdges() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Page",0,0,1000,1000),new TextRegion("Hidden",-200,0,-10,20),new TextRegion("Hello",-5,20,40,50)),1000,1000);
        assertEquals(1,r.size()); assertEquals(0,r.get(0).left); assertEquals(40,r.get(0).width());
    }
    @Test public void capsAtFortyNodesAndPreservesOrder() {
        List<TextRegion> input=new ArrayList<>();
        for(int i=0;i<50;i++) input.add(new TextRegion("Label "+i,0,i*10,100,i*10+9));
        List<TextRegion> r=TextRegion.select(input,1000,1000);
        assertEquals(40,r.size()); assertEquals("Label 39",r.get(39).text);
    }
}
