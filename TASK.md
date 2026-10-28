# 实时翻译 + AI 沟通助手 APP（MVP 任务书）

## 背景

用户英语水平有限，在使用 Upwork 等英文平台接单时，看不懂英文界面、不会回复客户消息。需要一个手机端工具：**实时翻译屏幕 + 生成建议回复（带中文解释）**。

## 目标（MVP，锁定范围，不要扩展）

一个 Android APP，实现：
1. **无障碍服务**（AccessibilityService）：抓取当前前台 App 屏幕上的文本
2. **悬浮球**：常驻屏幕，点击触发
3. **点击后**：抓当前屏幕文本 → 调 LLM → 悬浮窗展示三样东西：
   - ① 中文翻译/解释（当前屏幕在说什么）
   - ② 建议的英文回复（可直接复制粘贴发给客户）
   - ③ 中文说明（让用户确认回复没问题）
4. **权限引导**：首次启动引导开启「无障碍服务」+「悬浮窗」权限

## 技术方案

- **平台**：Android（用户手机是 Android）
- **语言**：Kotlin 或 Java（选你顺手的）
- **核心组件**：
  - `AccessibilityService` 子类：`onAccessibilityEvent` 里遍历 `AccessibilityNodeInfo` 树，提取可见文本
  - `Service` + `WindowManager`：悬浮球（`TYPE_APPLICATION_OVERLAY`）
  - 悬浮结果面板：`LinearLayout` 弹窗，含「复制」按钮
  - 网络：调 DeepSeek API（OpenAI 兼容格式）
- **LLM 调用**（复用 ZhenCheck 现有管道，同样的 DeepSeek）：
  - `POST {base}/chat/completions`，`Authorization: Bearer {key}`
  - `base=https://api.deepseek.com/v1`，`model=deepseek-chat`
  - 密钥从 APP 内一个「设置」页让用户填（**不硬编码、不打包进代码**）

## LLM Prompt（和 Web 版沟通助手一致）

```
你是海外自由职业者（在 Upwork 提供"中国供应商验证/尽调"服务）的沟通助手。用户英语不好，你帮他理解客户消息并生成回复。

对输入的消息，输出严格的 JSON：
{
  "explain_zh": "这条消息的中文解释——对方在说什么、想要什么、语气和意图；如果含糊，指出需要澄清的点",
  "reply_en": "建议的英文回复——Upwork 自由职业者口吻，专业、友好、简洁、自然",
  "reply_zh": "英文回复的中文说明"
}

硬性要求：
1. 诚实口径：绝不承诺"验证=100%安全"、绝不虚构能力；
2. 英文回复 80 词以内，口语化；
3. 如果客户在谈价、催进度、问能力，回复要针对具体情况，不要套模板；
4. 价格部分用 [价格] 占位并提醒用户填写，不要编造具体数字。
```

## 明确不做（避免无底洞）

- ❌ iOS 版本
- ❌ 语音翻译 / 实时语音对话
- ❌ 复杂主题、多语言模型切换 UI
- ❌ 抓屏后自动识别"这是客户消息还是界面文字"（第一版全部抓取，让 LLM 判断）
- ❌ 上架应用商店（第一版 sideload APK 即可，或后续再谈上架）

## 验收标准

1. 安装 APK → 按引导开无障碍 + 悬浮窗权限
2. 打开 Upwork 任意页面 → 点悬浮球 → 悬浮窗显示当前屏幕文本的中文解释 + 建议英文回复 + 中文说明
3. 英文回复能一键复制
4. 不同 App（Upwork、浏览器）下抓屏不崩溃

## 交付物

- 完整 Android 工程源码（可 `gradlew assembleDebug` 出 APK）
- 一份简短的构建/安装说明（README）
- 密钥配置说明（在 APP 设置页填 DeepSeek key，不硬编码）
