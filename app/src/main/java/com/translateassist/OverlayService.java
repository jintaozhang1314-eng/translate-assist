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
        removePanel();
        if (!ScreenTextService.isConnected()) { showMessage("无障碍服务未连接，请回 APP 开启权限。"); return; }
        String text = ScreenTextService.capture();
        if (text.trim().isEmpty()) { showMessage("未读到可见文字。请切换到目标应用后重试；图片或受保护页面可能不支持。"); return; }
        busy=true; ball.setText("…"); showMessage((replyMode ? "正在生成建议回复…" : "正在逐段翻译当前屏幕…") + "\n当前文字将发送至 DeepSeek。");
        int request = ++generation;
        pending = worker.submit(() -> {
            Translation result = null; ScreenTranslation screen = null; String error = null;
            try {
                DeepSeekClient client = new DeepSeekClient();
                String key = new KeyStore(this).load();
                if (replyMode) result = client.translate(text, key);
                else screen = client.translateScreen(text, key);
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
                if (translated != null) showTranslation(translated);
                else if (value != null) showResult(value);
                else showMessage(message);
            });
        });
    }
    private LinearLayout content() {
        removePanel(); panel = new LinearLayout(this); panel.setOrientation(LinearLayout.VERTICAL); panel.setPadding(dp(16),dp(10),dp(16),dp(10)); panel.setBackgroundColor(Color.WHITE);
        Button close = new Button(this); close.setText(busy ? "取消并关闭" : "关闭");
        close.setOnClickListener(v -> { generation++; if (pending != null) pending.cancel(true); busy=false; if (ball != null) ball.setText("译"); removePanel(); }); panel.addView(close);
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
    private void showTranslation(ScreenTranslation result) {
        LinearLayout box=content();
        box.addView(label("当前屏幕 · 英中对照"));
        box.addView(copyButton("复制全部英中对照",result.copyText()));
        ScrollView scroll=new ScrollView(this);
        LinearLayout body=new LinearLayout(this); body.setOrientation(LinearLayout.VERTICAL); scroll.addView(body);
        for (int i=0; i<result.originals.size(); i++) {
            TextView original=label(result.originals.get(i)); original.setTextIsSelectable(true);
            original.setTypeface(null,android.graphics.Typeface.BOLD);
            body.addView(original);
            TextView chinese=label(result.chinese.get(i)); chinese.setTextIsSelectable(true); body.addView(chinese);
            View divider=new View(this); divider.setBackgroundColor(Color.LTGRAY);
            body.addView(divider,new LinearLayout.LayoutParams(-1,dp(1)));
        }
        box.addView(scroll,new LinearLayout.LayoutParams(-1,0,1)); attach();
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
    @Override public void onDestroy() { destroyed=true; generation++; if (pending!=null) pending.cancel(true); worker.shutdownNow(); main.removeCallbacksAndMessages(null); removePanel(); if(ball!=null) { try { windows.removeView(ball); } catch(RuntimeException ignored) {} ball=null; } stopForeground(STOP_FOREGROUND_REMOVE); super.onDestroy(); }
    @Override public IBinder onBind(Intent intent) { return null; }
}
