package com.translateassist;

import org.junit.Test;
import static org.junit.Assert.*;

public class BallGestureTest {
    @Test public void tapEmitsClickOnly() {
        BallGesture g=new BallGesture(10); g.down(0,0); assertFalse(g.move(3,4));
        assertTrue(g.up()); assertFalse(g.longPress()); assertFalse(g.up());
    }
    @Test public void longPressDoesNotAlsoClickOnRelease() {
        BallGesture g=new BallGesture(10); g.down(0,0); assertTrue(g.longPress());
        assertFalse(g.longPress()); assertFalse(g.move(40,40)); assertFalse(g.up());
    }
    @Test public void dragCancelsLongPressEvenIfFingerReturns() {
        BallGesture g=new BallGesture(10); g.down(0,0); assertTrue(g.move(11,0));
        assertTrue(g.move(0,0)); assertFalse(g.longPress()); assertFalse(g.up());
    }
    @Test public void cancelledGestureNeverEmitsAction() {
        BallGesture g=new BallGesture(10); g.down(0,0); g.cancel();
        assertFalse(g.longPress()); assertFalse(g.move(20,20)); assertFalse(g.up());
    }
    @Test public void nextGestureDoesNotRetainLongPressState() {
        BallGesture g=new BallGesture(10); g.down(0,0); assertTrue(g.longPress()); g.up();
        g.down(20,20); assertTrue(g.up());
    }
}
