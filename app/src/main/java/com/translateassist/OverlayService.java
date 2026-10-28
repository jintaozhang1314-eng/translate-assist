package com.translateassist;

import android.app.*;
import android.content.*;
import android.graphics.Color;
import android.graphics.PixelFormat;
import android.os.*;
import android.provider.Settings;
import android.view.*;
import android.widget.*;
import java.util.concurrent.*;

public final class OverlayService extends Service {
    private WindowManager windows;
    private BallView ball;
    private LinearLayout panel;
    private final java.util.List<View> nodeOverlays=new java.util.ArrayList<>();
    private View clearControl;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private Future<?> pending;
    private boolean busy, destroyed;
    private int generation;
    @Override public void onCreate() {
        super.onCreate(); windows = getSystemService(WindowManager.class);
        NotificationManager manager = getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel("translation", "悬浮翻译", NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        PendingIntent stop = PendingIntent.getService(this, 1, new Intent(this, OverlayService.class).setAction("STOP"), PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification notification = new Notification.Builder(this, "translation").setSmallIcon(R.drawable.ic_translate)
                .setContentTitle("翻译悬浮球已开启").setContentText("单击翻译，长按生成回复；点此管理设置")
                .setContentIntent(open).setOngoing(true).addAction(new Notification.Action.Builder(null, "停止", stop).build()).build();
        startForeground(1, notification);
    }
    @Override public int onStartCommand(Intent intent, int flags, int id) {
        if (intent != null && "STOP".equals(intent.getAction())) { stopSelf(); return START_NOT_STICKY; }
        if (!Settings.canDrawOverlays(this)) { stopSelf(); return START_NOT_STICKY; }
        if (ball == null) showBall();
        return START_NOT_STICKY;
    }
    private int dp(int value) { return (int) (value * getResources().getDisplayMetrics().density + 0.5f); }
    private WindowManager.LayoutParams params(int width, int height) {
        WindowManager.LayoutParams value = new WindowManager.LayoutParams(width, height, WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, PixelFormat.TRANSLUCENT);
        value.gravity = Gravity.TOP | Gravity.START; return value;
    }
    private static final class BallView extends TextView {
        BallView(Context context) { super(context); }
        @Override public boolean performClick() { return super.performClick(); }
    }
    private void showBall() {
        ball = new BallView(this); ball.setText("译"); ball.setTextSize(22); ball.setTextColor(Color.WHITE); ball.setGravity(Gravity.CENTER);
        android.graphics.drawable.GradientDrawable background = new android.graphics.drawable.GradientDrawable();
        background.setColor(Color.rgb(36,87,197)); background.setCornerRadius(dp(30)); ball.setBackground(background);
        ball.setContentDescription("单击翻译当前屏幕，长按生成回复，移动手指可拖动");
        WindowManager.LayoutParams position = params(dp(56), dp(56)); position.x = dp(12); position.y = dp(160);
        ball.setOnClickListener(v -> { if (!busy) runTask(false); });
        ball.setOnLongClickListener(v -> { if (!busy) runTask(true); return true; });
        ball.setOnTouchListener(new View.OnTouchListener() {
            float downX, downY; int startX, startY;
            final BallGesture gesture = new BallGesture(ViewConfiguration.get(OverlayService.this).getScaledTouchSlop());
            final Runnable longPress = () -> { if (gesture.longPress()) ball.performLongClick(); };
            public boolean onTouch(View view, android.view.MotionEvent event) {
                switch (event.getActionMasked()) {
                    case MotionEvent.ACTION_DOWN:
                        downX=event.getRawX(); downY=event.getRawY(); startX=position.x; startY=position.y;
                        gesture.down(downX, downY);
                        main.postDelayed(longPress, ViewConfiguration.getLongPressTimeout());
                        return true;
                    case MotionEvent.ACTION_MOVE:
                        float dx=event.getRawX()-downX, dy=event.getRawY()-downY;
                        if (gesture.move(event.getRawX(),event.getRawY())) {
                            main.removeCallbacks(longPress);
                            android.util.DisplayMetrics metrics = new android.util.DisplayMetrics();
                            windows.getDefaultDisplay().getMetrics(metrics);
                            android.graphics.Rect bounds = new android.graphics.Rect(0, 0, metrics.widthPixels, metrics.heightPixels);
                            position.x=Math.max(0,Math.min(bounds.width()-dp(56),startX+(int)dx));
                            position.y=Math.max(0,Math.min(bounds.height()-dp(56),startY+(int)dy));
                            try { windows.updateViewLayout(ball,position); } catch (RuntimeException e) { stopSelf(); }
                        }
                        return true;
                    case MotionEvent.ACTION_UP:
                        main.removeCallbacks(longPress);
                        if (gesture.up()) view.performClick();
                        return true;
                    case MotionEvent.ACTION_POINTER_DOWN:
                    case MotionEvent.ACTION_CANCEL:
                        main.removeCallbacks(longPress); gesture.cancel(); return true;
                    default: return false;
                }
            }
        });
        try { windows.addView(ball,position); } catch (RuntimeException e) { stopSelf(); }
    }
    private void runTask(boolean replyMode) {
        removePanel(); clearNodeOverlays();
        if (!ScreenTextService.isConnected()) { taskMessage(replyMode,"无障碍服务未连接，请回 APP 开启权限。"); return; }
        java.util.List<TextRegion> regions=replyMode ? java.util.Collections.emptyList() : ScreenTextService.captureNodes();
        String text=replyMode ? ScreenTextService.capture() : "";
        if (replyMode ? text.trim().isEmpty() : regions.isEmpty()) {
            taskMessage(replyMode,"未读到可翻译的文字。图片、中文、URL、数字或受保护节点将跳过，请切换页面重试。"); return;
        }
        busy=true; ball.setText("…");
        if (replyMode) showMessage("正在生成建议回复…\n当前文字将发送至 DeepSeek。");
        else { showClearControl(); taskMessage(false,"正在分批翻译最多 80 个英文节点…"); }
        int request = ++generation;
        pending = worker.submit(() -> {
            Translation result = null; ScreenTranslation screen = null; String error = null;
            try {
                DeepSeekClient client = new DeepSeekClient();
                String key = new KeyStore(this).load();
                if (replyMode) result = client.translate(text, key);
                else {
                    java.util.List<String> originals=new java.util.ArrayList<>();
                    for (TextRegion region:regions) originals.add(region.text);
                    screen = client.translateNodes(originals, key);
                }
            }
            catch (DeepSeekClient.UserError e) { error=e.getMessage(); }
            catch (org.json.JSONException e) { error=replyMode ? "模型返回格式不完整或回复超过 80 词，请重试。" : "翻译段落不完整或格式有误，请重试。"; }
            catch (java.net.SocketTimeoutException e) { error="请求超时，请稍后重试。"; }
            catch (java.io.IOException e) { error="网络连接失败，请检查网络后重试。"; }
            catch (Exception e) { error="无法读取密钥或处理结果，请在 APP 重新保存密钥后重试。"; }
            Translation value=result; ScreenTranslation translated=screen; String message=error;
            main.post(() -> {
                if (destroyed || request != generation) return;
                busy=false; ball.setText("译");
                if (translated != null) showTranslation(translated,regions);
                else if (value != null) showResult(value);
                else { if (!replyMode) clearNodeOverlays(); taskMessage(replyMode,message); }
            });
        });
    }
    private LinearLayout content() {
        removePanel(); panel = new LinearLayout(this); panel.setOrientation(LinearLayout.VERTICAL); panel.setPadding(dp(16),dp(10),dp(16),dp(10)); panel.setBackgroundColor(Color.WHITE);
        Button close = new Button(this); close.setText(busy ? "取消并关闭" : "关闭");
        close.setOnClickListener(v -> cancelTask()); panel.addView(close);
        return panel;
    }
    private TextView label(String text) { TextView view=new TextView(this); view.setText(text); view.setTextSize(16); view.setTextColor(Color.rgb(25,30,40)); view.setPadding(0,dp(8),0,dp(8)); return view; }
    private void attach() {
        int width = getResources().getDisplayMetrics().widthPixels;
        int height = getResources().getDisplayMetrics().heightPixels;
        WindowManager.LayoutParams position=params(Math.min(dp(380), width-dp(24)), WindowManager.LayoutParams.WRAP_CONTENT);
        position.gravity=Gravity.CENTER; position.flags |= WindowManager.LayoutParams.FLAG_SECURE;
        // Constrain the entire panel, preserving scrolling and the close control on small screens.
        panel.setLayoutParams(new android.view.ViewGroup.LayoutParams(position.width,Math.min(dp(520),height-dp(80))));
        position.height=Math.min(dp(520),height-dp(80));
        try { windows.addView(panel,position); } catch (RuntimeException e) { stopSelf(); }
    }
    private void showMessage(String message) { LinearLayout box=content(); ScrollView scroll=new ScrollView(this); scroll.addView(label(message)); box.addView(scroll,new LinearLayout.LayoutParams(-1,0,1)); attach(); }
    private void showResult(Translation result) {
        LinearLayout box=content(); ScrollView scroll=new ScrollView(this); LinearLayout body=new LinearLayout(this); body.setOrientation(LinearLayout.VERTICAL); scroll.addView(body);
        body.addView(label("① 当前屏幕的中文解释\n"+result.explainZh)); body.addView(label("② 建议英文回复\n"+result.replyEn)); body.addView(label("③ 回复的中文说明\n"+result.replyZh));
        body.addView(label("发送前请确认内容；如有 [价格] 请手动填写。"));
        body.addView(copyButton("复制英文回复",result.replyEn));
        box.addView(scroll,new LinearLayout.LayoutParams(-1,0,1)); attach();
    }
    private void taskMessage(boolean replyMode, String message) {
        if (replyMode) showMessage(message);
        else Toast.makeText(this,message,Toast.LENGTH_LONG).show();
    }
    private void cancelTask() {
        generation++; if (pending!=null) pending.cancel(true); busy=false;
        if (ball!=null) ball.setText("译");
        removePanel(); clearNodeOverlays();
    }
    // getBoundsInScreen uses physical left-origin coordinates, including in RTL locales.
    @android.annotation.SuppressLint("RtlHardcoded")
    private WindowManager.LayoutParams screenParams(int width, int height, int x, int y) {
        WindowManager.LayoutParams p=params(width,height);
        p.gravity=Gravity.TOP | Gravity.LEFT;
        p.flags |= WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS;
        p.x=x; p.y=y;
        if (Build.VERSION.SDK_INT>=28) p.layoutInDisplayCutoutMode=WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES;
        if (Build.VERSION.SDK_INT>=30) p.setFitInsetsTypes(0);
        return p;
    }
    private void showClearControl() {
        if (clearControl!=null) return;
        Button close=new Button(this); close.setText("✕"); close.setTextSize(20);
        close.setContentDescription("取消翻译并清除全部节点覆盖"); close.setPadding(0,0,0,0);
        close.setOnClickListener(v -> cancelTask());
        android.util.DisplayMetrics metrics=new android.util.DisplayMetrics();
        windows.getDefaultDisplay().getRealMetrics(metrics);
        clearControl=close;
        try { windows.addView(close,screenParams(dp(48),dp(48),Math.max(0,metrics.widthPixels-dp(60)),dp(48))); }
        catch (RuntimeException e) { clearControl=null; stopSelf(); }
    }
    private void showTranslation(ScreenTranslation result, java.util.List<TextRegion> regions) {
        // Every text node owns one small window. Never allocate a full-screen container.
        try {
            int maxOverlap=1;
            for (int i=0; i<regions.size(); i++) {
                if (!result.translated.get(i)) continue;
                int count=0;
                for (int j=0; j<regions.size(); j++)
                    if (result.translated.get(j) && regions.get(i).overlaps(regions.get(j))) count++;
                maxOverlap=Math.max(maxOverlap,count);
            }
            float opacity=1f;
            if (Build.VERSION.SDK_INT>=31) {
                float limit=Math.min(0.8f,getSystemService(android.hardware.input.InputManager.class).getMaximumObscuringOpacityForTouch());
                opacity=(float)(1-Math.pow(1-limit,1.0/maxOverlap));
                opacity=Math.max(0f,opacity-0.0001f); // Stay below threshold after float rounding.
            }
            for (int i=0; i<regions.size(); i++) {
                if (!result.translated.get(i)) continue; // Missing translations leave actual English untouched.
                TextRegion region=regions.get(i);
                TextView translated=new TextView(this);
                translated.setText(result.chinese.get(i)); translated.setTextColor(Color.BLACK);
                translated.setBackgroundColor(Color.WHITE); translated.setPadding(0,0,0,0);
                translated.setIncludeFontPadding(false); translated.setGravity(Gravity.CENTER_VERTICAL | Gravity.START);
                translated.setAutoSizeTextTypeUniformWithConfiguration(8,24,1,android.util.TypedValue.COMPLEX_UNIT_SP);
                translated.setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS);
                WindowManager.LayoutParams p=screenParams(region.width(),region.height(),region.left,region.top);
                p.flags |= WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE | WindowManager.LayoutParams.FLAG_SECURE;
                // Include overlapping sibling windows in Android 12+ combined obscuring opacity.
                p.alpha=opacity;
                windows.addView(translated,p); nodeOverlays.add(translated);
            }
            if (clearControl!=null) { windows.removeView(clearControl); clearControl=null; }
            showClearControl();
            if (ball!=null) { WindowManager.LayoutParams p=(WindowManager.LayoutParams)ball.getLayoutParams(); windows.removeView(ball); windows.addView(ball,p); }
            if (result.missingCount()>0) taskMessage(false,"有 "+result.missingCount()+" 处未翻译，已保留英文原文。");
        } catch (RuntimeException e) { clearNodeOverlays(); taskMessage(false,"无法显示节点覆盖，请检查悬浮窗权限后重试。"); }
    }
    private void clearNodeOverlays() {
        for (View view:nodeOverlays) { try { windows.removeView(view); } catch (RuntimeException ignored) {} }
        nodeOverlays.clear();
        if (clearControl!=null) { try { windows.removeView(clearControl); } catch (RuntimeException ignored) {} clearControl=null; }
    }
    private Button copyButton(String title, String text) {
        Button copy=new Button(this); copy.setText(title); copy.setOnClickListener(v -> {
            ClipData clip=ClipData.newPlainText(title,text);
            if (Build.VERSION.SDK_INT>=33) { android.os.PersistableBundle extras=new android.os.PersistableBundle(); extras.putBoolean("android.content.extra.IS_SENSITIVE",true); clip.getDescription().setExtras(extras); }
            getSystemService(ClipboardManager.class).setPrimaryClip(clip);
            Toast.makeText(this,"已复制，请确认后使用",Toast.LENGTH_SHORT).show();
        }); return copy;
    }
    private void removePanel() { if (panel != null) { try { windows.removeView(panel); } catch (RuntimeException ignored) {} panel=null; } }
    @Override public void onDestroy() { destroyed=true; generation++; if (pending!=null) pending.cancel(true); worker.shutdownNow(); main.removeCallbacksAndMessages(null); removePanel(); clearNodeOverlays(); if(ball!=null) { try { windows.removeView(ball); } catch(RuntimeException ignored) {} ball=null; } stopForeground(STOP_FOREGROUND_REMOVE); super.onDestroy(); }
    @Override public IBinder onBind(Intent intent) { return null; }
}
