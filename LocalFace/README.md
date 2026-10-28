# 本地视频换脸：安卓实验原型

这是源代码原型，不是经过验证的成品或 APK。

## 环境与构建
Android Studio，JDK 17，Android SDK 35。用 Android Studio 打开本目录，同步 Gradle 后通过 Build > Build APK(s) 构建。首次构建需要联网下载依赖。已补充 Gradle 8.9 Wrapper，可直接命令行构建。运行建议 Android 10 及以上。

## 操作
选择清晰正脸照片，选择单人短视频，点击开始处理。结果保存至 Movies/LocalFace。
内置 ML Kit face-detection 16.1.7 检测模型，不申请 INTERNET 权限，不调用大模型。构建时下载依赖与运行时本地处理是两个不同阶段。

## 当前实现与限制
- 逐帧检测最大人脸，以双眼和嘴部三点仿射对齐，椭圆区域贴合。
- H.264 MP4，无音轨，固定 15fps，最多 30 秒，长边最多 720 像素。
- 输出带 AI FACE SWAP 标记。
- 尚未实现身份生成模型、肤色匹配、柔边融合、遮挡处理、目标身份锁定及跟踪平滑。多人视频可能切换目标；侧脸和遮挡可能失效。
- MediaMetadataRetriever 逐帧取图速度较慢；长任务未放入前台服务，请保持页面打开，不旋转屏幕。
- 设备编码器是否支持 Canvas 输入 Surface 仍需真机实测，部分设备可能需要改为 EGL 绘制。此原型的运行和换脸效果尚未经过真机验收。
- 这是功能研究起点，尚不具备自然视频换脸成品效果。

下一阶段应先在真机验证解码/编码链路，再增加原声复用、网格变形、色彩融合和时间平滑。

## 本仓库构建与下载

这是独立工程，位于翻译助手仓库的 `LocalFace/`，不替换根目录的翻译助手工程。

```sh
cd LocalFace
# JAVA_HOME 指向完整 JDK 17，ANDROID_HOME 指向 Android SDK
./gradlew assembleDebug lintDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

APK 输出：`LocalFace/app/build/outputs/apk/debug/app-debug.apk`（从仓库根目录计算）。

GitHub Actions 选择 **LocalFace APK**，可手动 Run workflow；成功后下载 **LocalFace-debug-APK** artifact 并解压安装。支持的最低系统为 Android 9，但保存视频目前要求 Android 10+，建议使用 Android 10 或更高。Debug APK 供原型测试，不是发布版。

## 本次交付验证（2026-10-29）

`assembleDebug` 和 `lintDebug` 已通过。Lint 为 0 个错误、9 个警告（原型的文字资源化、缺少专用图标及备份规则提示）。APK Debug 签名校验通过，包名 `com.localface`；最终安装包没有 INTERNET / ACCESS_NETWORK_STATE 权限。原型没有提供自动测试，本次未进行真机视频处理或换脸质量验收。

为构建补齐了 Gradle Wrapper、AndroidX 配置、独立 GitHub Actions，并将 `orientation=1` 改为等价的 `LinearLayout.VERTICAL`。Manifest 显式移除依赖引入的联网权限，保持本地处理设计。没有扩展视频处理功能。

本地 APK SHA-256：`f530819a2340bc7b8806984549da56f35af540abcc0370f2966b12e49ab9288a`。GitHub Actions 使用自身 Debug 签名，生成文件的哈希可不同。
