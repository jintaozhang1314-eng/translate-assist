package com.translateassist;

/** State shared by the timeout and touch listener; a gesture can emit only one action. */
final class BallGesture {
    private final int slop;
    private float x, y;
    private boolean active, dragged, longPressed;

    BallGesture(int slop) { this.slop = slop; }
    void down(float x, float y) { this.x=x; this.y=y; active=true; dragged=false; longPressed=false; }
    boolean move(float x, float y) {
        if (!active || longPressed) return false;
        if (Math.hypot(x-this.x, y-this.y) > slop) dragged=true;
        return dragged;
    }
    boolean longPress() {
        if (!active || dragged || longPressed) return false;
        longPressed=true;
        return true;
    }
    boolean up() {
        boolean click=active && !dragged && !longPressed;
        cancel();
        return click;
    }
    void cancel() { active=false; dragged=false; longPressed=false; }
}
