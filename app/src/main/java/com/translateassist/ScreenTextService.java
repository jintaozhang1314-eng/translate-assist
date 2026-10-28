package com.translateassist;

import android.accessibilityservice.AccessibilityService;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import java.util.LinkedHashSet;
import java.util.Set;

public final class ScreenTextService extends AccessibilityService {
    private static ScreenTextService connected;
    private String lastVisibleText = "";
    private long lastScan;
    public static boolean isConnected() { return connected != null; }
    @Override protected void onServiceConnected() { connected = this; }
    @Override public void onAccessibilityEvent(AccessibilityEvent event) {
        if (event.getPackageName() == null || getPackageName().contentEquals(event.getPackageName())) return;
        long now = android.os.SystemClock.uptimeMillis();
        if (now - lastScan < 200) return;
        lastScan = now;
        // Inspect the current node tree, never event text or password fields. No network here.
        lastVisibleText = readCurrentScreen();
    }
    public static String capture() {
        // Always refresh at click time; do not translate stale cached content after switching apps.
        return connected == null ? "" : connected.readCurrentScreen();
    }
    public static java.util.List<TextRegion> captureNodes() {
        return connected == null ? java.util.Collections.emptyList() : connected.readNodes();
    }
    private java.util.List<TextRegion> readNodes() {
        AccessibilityNodeInfo root=null;
        try {
            root=getRootInActiveWindow();
            if (root==null || (root.getPackageName()!=null && getPackageName().contentEquals(root.getPackageName())))
                return java.util.Collections.emptyList();
            java.util.List<TextRegion> candidates=new java.util.ArrayList<>();
            collectNodes(root,candidates,new int[]{0},0);
            candidates.sort(java.util.Comparator.comparingInt(r -> r.nodeId));
            android.util.DisplayMetrics metrics=new android.util.DisplayMetrics();
            getSystemService(android.view.WindowManager.class).getDefaultDisplay().getRealMetrics(metrics);
            return TextRegion.select(candidates,metrics.widthPixels,metrics.heightPixels);
        } catch (IllegalStateException | SecurityException e) { return java.util.Collections.emptyList(); }
        finally { if (root!=null) root.recycle(); }
    }
    private boolean collectNodes(AccessibilityNodeInfo node, java.util.List<TextRegion> result, int[] visited, int depth) {
        if (visited[0]>=1500) return false;
        int nodeId=visited[0]++;
        if (depth>50 || node.isPassword()) return false;
        String text=node.isVisibleToUser() ? TextRegion.readableText(node.getText(),node.getContentDescription()) : "";
        boolean hasTextDescendant=false;
        for (int i=0; i<node.getChildCount() && visited[0]<1500; i++) {
            AccessibilityNodeInfo child=node.getChild(i);
            if (child!=null) {
                try { hasTextDescendant |= collectNodes(child,result,visited,depth+1); }
                finally { child.recycle(); }
            }
        }
        if (text.length()<=12000 && TextRegion.needsTranslation(text)) {
            android.graphics.Rect bounds=new android.graphics.Rect();
            node.getBoundsInScreen(bounds);
            result.add(new TextRegion(text,bounds.left,bounds.top,bounds.right,bounds.bottom,!hasTextDescendant,nodeId,visited[0]));
        }
        return !text.isEmpty() || hasTextDescendant;
    }
    private String readCurrentScreen() {
        AccessibilityNodeInfo root = null;
        try {
            root = getRootInActiveWindow();
            if (root == null) return "";
            if (root.getPackageName() != null && getPackageName().contentEquals(root.getPackageName())) return "";
            Set<String> lines = new LinkedHashSet<>();
            collect(root, lines, new int[]{0, 0}, 0);
            return String.join("\n", lines);
        } catch (IllegalStateException | SecurityException e) { return ""; }
        finally { if (root != null) root.recycle(); }
    }
    private void collect(AccessibilityNodeInfo node, Set<String> lines, int[] budget, int depth) {
        if (depth > 50 || budget[0]++ >= 1500 || budget[1] >= 12000 || node.isPassword()) return;
        if (node.isVisibleToUser()) {
            CharSequence text = node.getText();
            if (text == null || text.toString().trim().isEmpty()) text = node.getContentDescription();
            if (text != null) {
                String value = text.toString().trim();
                if (!value.isEmpty()) {
                    int remaining = 12000 - budget[1];
                    if (value.length() > remaining) value = value.substring(0, remaining);
                    if (lines.add(value)) budget[1] += value.length() + 1;
                }
            }
        }
        for (int i = 0; i < node.getChildCount() && budget[0] < 1500 && budget[1] < 12000; i++) {
            AccessibilityNodeInfo child = node.getChild(i);
            if (child != null) { try { collect(child, lines, budget, depth + 1); } finally { child.recycle(); } }
        }
    }
    @Override public void onInterrupt() { lastVisibleText = ""; }
    @Override public void onDestroy() { if (connected == this) connected = null; lastVisibleText = ""; super.onDestroy(); }
}
