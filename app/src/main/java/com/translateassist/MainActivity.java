package com.translateassist;

import android.app.Activity;
import android.app.AlertDialog;
import android.os.Bundle;
import android.content.Intent;
import android.net.Uri;
import android.provider.Settings;
import android.graphics.Color;
import android.text.InputType;
import android.view.WindowManager;
import android.widget.*;

public final class MainActivity extends Activity {
    private TextView status;
    private EditText keyInput;
    private KeyStore keys;
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        keys = new KeyStore(this);
        ScrollView scroll = new ScrollView(this);
        LinearLayout layout = new LinearLayout(this); layout.setOrientation(LinearLayout.VERTICAL); layout.setPadding(32, 48, 32, 32);
        scroll.addView(layout); setContentView(scroll);
        layout.setOnApplyWindowInsetsListener((view, insets) -> {
            view.setPadding(32 + insets.getSystemWindowInsetLeft(), 24 + insets.getSystemWindowInsetTop(), 32 + insets.getSystemWindowInsetRight(), 24 + insets.getSystemWindowInsetBottom());
            return insets;
        });
        TextView title = text("翻译 + AI 沟通助手", 26); layout.addView(title);
        layout.addView(text("先配置密钥和权限，再开启悬浮球。切换到 Upwork 或浏览器后，单击「译」在英文位置覆盖中文，长按生成建议回复；移动手指可拖动。点 ✕ 清除覆盖；滚动后请再点「译」刷新。", 16));
        layout.addView(text("隐私提示：无障碍服务可读取其他应用的可见文字。只有单击或长按悬浮球才发送至 DeepSeek，可能产生 API 费用。请避开敏感页面；建议回复需人工确认，不会自动发送。", 15));
        status = text("", 16); layout.addView(status);
        button(layout, "1. 开启无障碍服务", () -> new AlertDialog.Builder(this).setTitle("允许读取屏幕文字？")
                .setMessage("请在系统页面找到「翻译助手屏幕文字读取」并开启。它在本机读取可见文字，只有单击或长按悬浮球时才发给 DeepSeek。可随时在系统设置关闭。Android 13+ 侧载时可能需要在应用信息菜单允许受限设置。")
                .setPositiveButton("前往设置", (d,w) -> open(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))).setNegativeButton("取消", null).show());
        button(layout, "2. 允许显示悬浮窗", () -> open(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName()))));
        layout.addView(text("设置 · DeepSeek API Key", 20));
        keyInput = new EditText(this); keyInput.setSingleLine(true); keyInput.setHint("输入新密钥（不显示已保存密钥）");
        keyInput.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        keyInput.setImportantForAutofill(android.view.View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        keyInput.setSaveEnabled(false); layout.addView(keyInput);
        button(layout, "保存密钥", () -> {
            String value = keyInput.getText().toString().trim();
            if (value.isEmpty() || value.contains("\n") || value.contains("\r")) { toast("请输入有效密钥"); return; }
            try { keys.save(value); keyInput.setText(""); refresh(); toast("已加密保存在本机"); }
            catch (Exception e) { toast("密钥保存失败，请检查设备安全存储"); }
        });
        button(layout, "删除密钥", () -> new AlertDialog.Builder(this).setMessage("删除本机保存的密钥？")
                .setPositiveButton("删除", (d,w) -> { try { keys.save(""); keyInput.setText(""); refresh(); } catch (Exception e) { toast("删除失败，请重试"); } }).setNegativeButton("取消", null).show());
        button(layout, "开启悬浮球", () -> {
            if (!Settings.canDrawOverlays(this) || !ScreenTextService.isConnected()) { toast("请先开启两项权限，并等待无障碍服务连接"); return; }
            if (!keys.hasKey()) { toast("请先保存 DeepSeek 密钥"); return; }
            try {
                startForegroundService(new Intent(this, OverlayService.class));
                if (android.os.Build.VERSION.SDK_INT >= 33 && checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != android.content.pm.PackageManager.PERMISSION_GRANTED)
                    requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS}, 1);
                toast("已开启，请切换到要翻译的应用");
            } catch (RuntimeException e) { toast("无法开启悬浮球，请检查权限后重试"); }
        });
        button(layout, "停止悬浮球", () -> { stopService(new Intent(this, OverlayService.class)); toast("已停止"); });
        layout.addView(text("密钥由 Android Keystore 加密，不打包、不备份。固定使用 deepseek-chat；不支持语音或自动发送回复。受保护页面、图片文字及部分自绘界面可能无法读取。", 14));
    }
    private TextView text(String value, int size) { TextView view = new TextView(this); view.setText(value); view.setTextSize(size); view.setTextColor(Color.rgb(30,40,55)); view.setPadding(0,12,0,12); return view; }
    private void button(LinearLayout layout, String label, Runnable action) { Button button = new Button(this); button.setText(label); button.setOnClickListener(v -> action.run()); layout.addView(button); }
    private void toast(String value) { Toast.makeText(this, value, Toast.LENGTH_LONG).show(); }
    private void open(Intent intent) { try { startActivity(intent); } catch (RuntimeException e) { toast("此设备无法打开该设置页，请手动在系统设置中开启"); } }
    private void refresh() { status.setText(getString(R.string.permission_status, ScreenTextService.isConnected() ? "已连接" : "未连接", Settings.canDrawOverlays(this) ? "已允许" : "未允许", keys.hasKey() ? "已保存" : "未设置")); }
    @Override protected void onResume() { super.onResume(); refresh(); }
}
