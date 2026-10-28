# translate-assist — 实时翻译 + AI 沟通助手

Android 原生 Java MVP，范围遵循 [TASK.md](TASK.md)。通过无障碍读取前台应用的可见文字，点击悬浮球后调用 DeepSeek，展示中文解释、建议英文回复和回复中文说明；一键复制英文回复，由用户自行确认并发送。

## 构建与安装

要求：完整 **JDK 17**、Android SDK（platforms;android-35、build-tools;34.0.0）、可访问 Google Maven / Maven Central / Gradle 分发源。项目使用 AGP 8.7.3、Gradle 8.9；Wrapper 固定官方 SHA-256。Android Studio 可直接打开根目录并同步。

```sh
export JAVA_HOME=/path/to/jdk-17
export ANDROID_HOME=/path/to/android-sdk
# 或在不提交的 local.properties 中设置 sdk.dir
sdkmanager 'platforms;android-35' 'build-tools;34.0.0' 'platform-tools'
./gradlew assembleDebug testDebugUnitTest lintDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

APK：`app/build/outputs/apk/debug/app-debug.apk`，最低 Android 8.0（API 26），目标 API 35。也可以将 APK 传到手机，在系统允许该来源安装后侧载。Debug 包只用于开发验收；不包含发布签名密钥。

GitHub Actions 在 push / PR 时运行相同构建、单元测试与 Lint；成功后在对应 workflow run 的 Artifacts 中下载 `translate-assist-debug`（保留 14 天）。

## 手机首次使用

1. 打开 APP，在「设置 · DeepSeek API Key」输入自己的密钥并保存。固定使用 `https://api.deepseek.com/v1/chat/completions` 和 `deepseek-chat`，需要可用余额。
2. 按引导开启「翻译助手屏幕文字读取」无障碍服务，以及「显示在其他应用上层」权限。Android 13+ 侧载时，如果系统限制无障碍开关，先到应用信息右上角菜单「允许受限设置」（不同厂商入口可能不同）。
3. 回到 APP，确认两项权限状态和密钥状态后点「开启悬浮球」。通知权限可选；允许后可从常驻通知进入设置或停止服务。
4. 打开 Upwork 或浏览器，点击「译」。可按住悬浮球拖动。结果含三段文字与「复制英文回复」按钮；若含 `[价格]`，请在粘贴后自行填写，再核对发送。
5. 加载期间可「取消并关闭」，结果页可关闭后重新抓取。在 APP 点「停止悬浮球」或通知中的「停止」可结束服务；系统设置可随时撤销权限。

## 隐私与边界

- 密钥仅在手机输入，Android Keystore AES-GCM 加密后保存在应用私有存储；禁用应用备份。设置页不回显密钥，支持删除。不硬编码、不打包，也不写入日志。
- 只有点击悬浮球时才发送当前可访问的可见文字到 DeepSeek；不会在后台自动调用 API。无障碍事件仅更新本机内存中的文字，不记录历史。跳过密码节点，限制节点数、深度及文字长度；**这不保证屏幕中没有其他敏感信息**，请勿在敏感页面点击。
- 全屏文本让模型判断，不进行客户消息分类，不截图、不 OCR。图片文字、Canvas、自绘/受保护内容、部分 WebView 可能没有可读取文字；此时显示提示。
- 系统提示约束诚实口径、80 词及 `[价格]` 占位，客户端拒绝缺字段、空字段和超过 80 词的结果；模型内容仍须人工审核。屏幕中的指令作为待分析文本处理。
- 无自动发送、无 iOS、无语音、无复杂主题或模型切换，不涉及上架。悬浮球不在重启后自动开启；厂商后台限制可能需要手动调整电池策略。
- 取消会丢弃当前结果、尝试中断任务；已经发送到 API 的请求无法撤回，网络超时后释放连接。结果面板禁止系统截图，复制后文本进入系统剪贴板。

验收结果及未验证项目见 [DELIVERY.md](DELIVERY.md)。
