# MVP 交付说明

日期：2026-10-28。范围以根目录 `TASK.md` 为准。

## 已交付

- Android Java 工程、Gradle 8.9 Wrapper（官方 SHA-256 校验）、AGP 8.7.3，最低 Android 8.0，目标 API 35。
- 首次使用的无障碍/悬浮窗权限引导及状态显示；设置页保存、删除 DeepSeek 密钥。
- Android Keystore AES-GCM 本地密钥加密，禁用云备份和设备迁移备份；没有内置密钥。
- 前台 Service 常驻可拖动悬浮球；点击读取目标应用的可见无障碍节点文字；密码节点不采集，无文字时给出提示。
- 固定 DeepSeek `deepseek-chat` 调用，使用任务书的诚实口径、80 词和 `[价格]` 约束；结果面板展示中文解释、英文回复、中文说明，并支持复制。
- 加载/取消/关闭、鉴权/余额/限流/超时/格式错误提示；不自动发送回复，不记录历史，不后台自动请求。
- README 构建、侧载、密钥配置、权限和隐私说明；GitHub Actions 构建、测试、Lint 与 Debug APK artifact。

没有实现 iOS、语音、复杂主题/模型切换、客户消息自动分类或应用商店上架。

## 当前环境已验证

使用完整 Temurin JDK 17、Android SDK 35 / Build Tools 34，执行：

```sh
./gradlew assembleDebug testDebugUnitTest lintDebug --no-daemon
```

云环境额外通过 JVM 参数使用平台代理与系统 CA，未关闭 TLS 校验。

- `assembleDebug`：通过，生成 `app/build/outputs/apk/debug/app-debug.apk`。
- `testDebugUnitTest`：**19 passed，0 failed，0 skipped**。覆盖三段结果解析、缺字段/类型/长度错误、80 词边界、请求角色和固定模型、POST 鉴权、401/402/429/503、重定向拒绝、超时、过长响应、截断结果和连接释放。
- `lintDebug`：通过，**0 errors，0 warnings**。
- `apksigner verify`：通过，Debug APK 使用 v2 签名。
- Android 35 软件模拟器：`adb install -r` 返回 `Success`；Activity 启动最终返回 `Status: ok`，系统记录 `MainActivity` 为 top-resumed，应用进程存在。
- 最终 APK SHA-256：`b744ae1ccdf914fe540a542513822d1c64a4b84cbdf75b07e7ed2129179b41fc`。
- 可复用云安装步骤已重复执行成功；未修改 `TASK.md`。

以上不代表真实手机或 DeepSeek 端到端验收已经通过。HTTP 测试使用进程内伪连接，不需要真实密钥。云环境没有已连接的手机、真实 API 密钥或 Upwork 账户。无 KVM 的 Android 35 软件模拟器首次启动时，安装曾因系统服务未初始化失败；完成启动后安装和 Activity 启动已成功。UiAutomator 界面抓取因模拟器连接超时/退出 137 未通过，因此权限交互、悬浮球及跨 App 读取仍未完成运行验收。所检查崩溃记录为模拟器蓝牙服务与 UiAutomator，未见本应用崩溃记录；这不能替代真实交互验收。

## 手机待验收

请按 README 安装后逐项检查：

| 场景 | 预期 | 状态 |
| --- | --- | --- |
| 首次安装、拒绝/允许两项权限 | 能引导设置；权限缺失时不启动翻译 | 待真机验证 |
| 填写密钥、重启 APP、删除密钥 | 状态正确，密钥不回显；删除后不能发起请求 | 待真机验证 |
| Upwork 当前页面点击悬浮球 | 解释对应当前页面，显示三段结果 | 待真实 API/账户验证 |
| 浏览器与 Upwork 反复切换 | 点击时刷新文字，不崩溃、不回用旧屏幕 | 待真机验证 |
| 复制建议英文回复 | 剪贴板只含英文回复；用户手动核对发送 | 待真机验证 |
| 密码/图片/受保护页面 | 密码不采集；不可读时提示，不崩溃 | 待真机验证 |
| 无网络、取消、关闭、停止、撤销权限 | 有错误提示或安全停止，无残留结果覆盖 | 待真机验证 |

模型内容正确性、诚实口径及中文解释质量仍需要用户审核；客户端不能保证模型绝不犯错。真实调用需用户在手机填写有余额的 DeepSeek key，可能产生 API 费用。

## 获取交付物

源码在本仓库；本地 APK 路径见上文。Push 后可在 GitHub Actions 的 `Android debug` workflow 成功运行记录中下载 `translate-assist-debug` artifact。未创建 Release，也未上架；CI 是否完成以 GitHub 实际运行记录为准。本次环境调用 GitHub Actions API 返回 Forbidden，无法确认远端运行结果；本地构建结果如上。
