# 修复3：多次翻译卡住 + 字体无底色

## 问题1：多次翻译偶尔卡住、点悬浮球不出结果

### 根因（两个叠加）

1. **HTTP 超时过长 + 分批放大总时长**
   `DeepSeekClient.complete()` 现在 `connectTimeout=15000`（15s）、`readTimeout=45000`（45s）。
   屏幕翻译走 `translateNodes`，80 个节点每批 6 个 ≈ 14 批，单批最坏 60s，总时长最坏可到 **14 分钟**。
   期间 worker 是单线程，悬浮球一直显示"…"，用户感知就是"卡死"。

2. **取消/再次点击后，旧任务仍占着单线程 worker**
   - worker 是 `Executors.newSingleThreadExecutor()`，只有一个线程。
   - `cancelTask()` 用 `pending.cancel(true)` 试图中断，但 `HttpsURLConnection` 的
     connect/read **不响应线程 interrupt**，旧任务会继续阻塞到超时才退出。
   - `cancelTask()` 已把 `busy=false`，用户再点悬浮球 → 新任务 `worker.submit()` 排队，
     但旧任务还在阻塞，新任务被堵住 → 表现为"点了没反应 / 不出结果"。

### 修复（3 处，代码级）

**改动 A：缩短超时（DeepSeekClient.java 第 73 行）**

```java
// 旧
connection.setConnectTimeout(15000); connection.setReadTimeout(45000);
// 新
connection.setConnectTimeout(8000); connection.setReadTimeout(20000);
```

单批 6 段正常 2–5 秒返回，8s connect + 20s read 足够；最坏单批 28s、14 批约 6 分钟，
且配合改动 B 可被立即丢弃，不再无限等待。

**改动 B：每次任务前强制清空旧 worker（OverlayService.java）**

把第 20 行的 `final` 去掉，让 worker 可重建：

```java
// 旧
private final ExecutorService worker = Executors.newSingleThreadExecutor();
// 新
private ExecutorService worker = Executors.newSingleThreadExecutor();
```

新增私有方法（放在 `runTask` 附近）：

```java
private void resetWorker() {
    if (worker != null) worker.shutdownNow();
    worker = Executors.newSingleThreadExecutor();
    pending = null;
}
```

在 `runTask()` 开头、`removePanel(); clearNodeOverlays();` 之后立即调用：

```java
private void runTask(boolean replyMode) {
    removePanel(); clearNodeOverlays();
    resetWorker();                       // 新增：丢弃上一次未完成的翻译任务
    if (!ScreenTextService.isConnected()) { ... }
    ...
}
```

在 `cancelTask()` 里用 `resetWorker()` 取代 `pending.cancel(true)`：

```java
// 旧
private void cancelTask() {
    generation++; if (pending!=null) pending.cancel(true); busy=false;
    ...
}
// 新
private void cancelTask() {
    generation++; resetWorker(); busy=false;
    ...
}
```

`onDestroy()` 保持 `worker.shutdownNow()` 不变（worker 可能已被重建，用字段引用即可）。

**改动 C：批循环已具备中断检查，无需新增（确认保留即可）**

`DeepSeekClient.translateNodes()` 第 46 行已有：

```java
if (Thread.currentThread().isInterrupted()) throw new java.io.InterruptedIOException("翻译已取消");
```

配合改动 B 的 `shutdownNow()`（会置中断标志），旧任务在下一批/下一次尝试前会立即退出，
不再阻塞新任务。

### 效果

- 点一次翻译，最多等一批（≈28s）内出结果；
- 翻译中再点悬浮球或点 ✕，旧任务立即作废，新任务立刻执行，不排队、不假死；
- 网络异常/超时仍走原有错误提示（"网络连接失败/请求超时"），不会静默卡住。

---

## 问题2：翻译字体无底色，中英文字叠加看不清

### 根因

`OverlayService.showTranslation()` 里其实已经写了 `translated.setBackgroundColor(Color.WHITE)`，
但随后被第 201–206 行的 `opacity` 计算稀释了：

```java
float opacity=1f;
if (Build.VERSION.SDK_INT>=31) {
    float limit=Math.min(0.8f, getSystemService(InputManager.class).getMaximumObscuringOpacityForTouch());
    opacity=(float)(1-Math.pow(1-limit, 1.0/maxOverlap));
    opacity=Math.max(0f, opacity-0.0001f);
}
...
p.alpha=opacity;   // 第 219 行
```

`p.alpha` 作用在整个悬浮窗（白底 + 黑字一起变半透明）。当 `maxOverlap` 较大时
（节点重叠多，比如 limit=0.8、maxOverlap=4 → opacity≈0.33），白底只剩 33% 不透明，
英文原文透出来，与中文叠在一起。

关键点：**`screenParams()` 已加 `FLAG_NOT_TOUCHABLE`（第 217 行），而
`getMaximumObscuringOpacityForTouch()` 的遮挡限制只针对"可触摸"窗口，
`FLAG_NOT_TOUCHABLE` 窗口根本不受该限制约束。** 所以这段 opacity 计算是多余且有害的。

### 修复（1 处）

删除整段 opacity 计算，固定不透明：

```java
// 删除第 201–206 行的 if 块，改为：
float opacity = 1f;
```

即 `showTranslation()` 里最终：

```java
for (int i=0; i<regions.size(); i++) {
    if (!result.translated.get(i)) continue;
    TextRegion region=regions.get(i);
    TextView translated=new TextView(this);
    translated.setText(result.chinese.get(i)); translated.setTextColor(Color.BLACK);
    translated.setBackgroundColor(Color.WHITE);          // 保留：完全不透明白底
    translated.setPadding(0,0,0,0);
    ...
    p.alpha = 1f;                                        // 固定不透明，彻底盖住英文
    windows.addView(translated,p); nodeOverlays.add(translated);
}
```

`maxOverlap` 变量随之不再需要，可一并删掉（第 193–200 行），避免编译告警。

### 效果

- 每个翻译节点 = 不透明白底 + 黑字，完全盖住下方英文，不再叠加；
- 覆盖层仍 `FLAG_NOT_TOUCHABLE`，不影响点击原页面元素；
- Android 12+ 不会被系统判定为"遮挡触摸"（因为不可触摸窗口不参与该检测）。

---

## 验收标准

1. 连续翻译同一个页面 3–5 次，每次都正常出覆盖结果，无"点了没反应"；
2. 翻译进行中点 ✕ 或再点悬浮球，旧结果立即清除，新结果尽快出现；
3. 断网时点翻译，20s 内弹出"网络连接失败"提示，不死等 45s；
4. 覆盖层为不透明白底 + 黑色中文，英文原文被完全盖住、清晰可读；
5. `gradlew assembleDebug` 通过，APK 可安装运行。
