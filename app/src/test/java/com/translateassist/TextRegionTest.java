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
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Hello world",0,0,200,100,false,0,3),new TextRegion("Hello",0,0,80,20,true,1,2),new TextRegion("world",0,30,80,50,true,2,3)),1000,1000);
        assertEquals(2,r.size()); assertFalse(r.get(0).overlaps(r.get(1)));
    }
    @Test public void skipsFullscreenAndEmptyOffscreenBoundsAndClipsEdges() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Page",0,0,1000,1000),new TextRegion("Hidden",-200,0,-10,20),new TextRegion("Hello",-5,20,40,50)),1000,1000);
        assertEquals(1,r.size()); assertEquals(0,r.get(0).left); assertEquals(40,r.get(0).width());
    }
    @Test public void capsAtEightyNodesAndPreservesOrder() {
        List<TextRegion> input=new ArrayList<>();
        for(int i=0;i<90;i++) input.add(new TextRegion("Label "+i,0,i*10,100,i*10+9));
        List<TextRegion> r=TextRegion.select(input,1000,1000);
        assertEquals(80,r.size()); assertEquals("Label 79",r.get(79).text);
    }
    @Test public void acceptsLargeParagraphUpToThreeQuarters() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Long paragraph",0,0,1000,750),new TextRegion("Too large",0,0,1000,751)),1000,1000);
        assertEquals(1,r.size()); assertEquals("Long paragraph",r.get(0).text);
    }
    @Test public void prefersLeafEvenWhenAncestorBoundsAreSmaller() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("Container",0,0,50,20,false,0,2),new TextRegion("Leaf paragraph",0,0,500,300,true,1,2)),1000,1000);
        assertEquals(1,r.size()); assertEquals("Leaf paragraph",r.get(0).text);
    }
    @Test public void preservesOverlappingSiblingLeaves() {
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion("First card",0,0,200,100,true,1,2),new TextRegion("Second card",100,0,300,100,true,2,3)),1000,1000);
        assertEquals(2,r.size()); assertTrue(r.get(0).overlaps(r.get(1)));
    }
    @Test public void descriptionFallbackHandlesNullAndWhitespaceText() {
        assertEquals("Open project",TextRegion.readableText(null,"Open project"));
        assertEquals("Open project",TextRegion.readableText("  "," Open project "));
        assertEquals("Actual text",TextRegion.readableText("Actual text","Other description"));
        assertEquals("",TextRegion.readableText(null,null));
    }
    @Test public void preservesTotalCharacterBudget() {
        String longText=String.join("",Collections.nCopies(7000,"a"));
        List<TextRegion> r=TextRegion.select(Arrays.asList(new TextRegion(longText,0,0,500,100),new TextRegion(longText,0,200,500,300)),1000,1000);
        assertEquals(1,r.size());
    }
}
