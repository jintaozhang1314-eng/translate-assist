# LocalFace 私人电脑 GPU 处理端（0.4）

手机通过局域网向自己的 Windows 电脑提交任务，电脑离线执行 SCRFD 检测、ArcFace 身份、INSwapper 换脸、GFPGAN 修复和 BiSeNet 分割融合。手机上传完成后可以退出或锁屏，电脑继续运行。处理最高 720p、5/10/15 fps、最长 5 分钟，保留 AI 水印。模型与手机增强版相同，此次升级迁移计算位置，不宣称提升模型原生分辨率或已达到实时。

针对 GTX 1660 SUPER 6GB、16GB 内存采用单任务/单帧，限制各会话显存分配及 cuDNN 工作空间，禁止整任务静默回退 CPU。没有 Tensor Core 也可以使用 CUDA。部分形状等算子仍可能由 ONNX Runtime 放在 CPU。显存限额只是分配器限额，不保证所有显卡都能运行。**本环境没有 Windows/NVIDIA 1660，尚未实测 CUDA 安装、峰值显存、端到端速度或手机局域网联调。** 先用 3 秒预览，界面会报告实测速率和估计剩余时间，再决定是否处理完整视频。

## Windows 首次安装

1. 从 Actions 下载 `LocalFace-PC`，解压 `LocalFace-PC.zip` 到本地目录。必须保留 `LocalFace/desktop`、`LocalFace/tools` 和 `LocalFace/app/src/main/assets/models/manifest.json` 的相对位置。也可以直接拉取仓库。
2. 安装 **Python 3.11 x64**（含 Python Launcher）、最新适配显卡的 NVIDIA 驱动和 Microsoft Visual C++ 2015–2022 x64 运行库。安装 Python 时勾选添加 PATH。
3. 安装 FFmpeg，并确保新终端中 `ffmpeg -version`、`ffprobe -version` 都能运行。可用 `winget install --id Gyan.FFmpeg -e`，安装后重开终端。
4. 双击 `desktop/setup-windows.bat`。安装 GPU ONNX Runtime、匹配的 CUDA/cuDNN Python 依赖，下载并校验模型。首次需要网络和较多空间，建议至少 10GB 空闲。无需另装完整 CUDA Toolkit。模型校验或下载失败会停止；重跑会复用已下载的文件。
5. 双击 `desktop/start-windows.bat`。它会检查 FFmpeg、模型及每个网络是否成功启用 CUDA。错误会停留在终端，**不会退回 CPU 假装 GPU 已启用**。如 DLL 缺失，请检查 VC++ 运行库、NVIDIA 驱动和安装日志，勿在同一虚拟环境混装 `onnxruntime` CPU 包。
6. Windows 防火墙如提示，只允许 **专用网络**。手机和电脑连接同一可信 Wi-Fi；访客网络或 AP 隔离可能阻止互联。不要开放公网端口，也不要关闭整个防火墙。电脑需保持开机并关闭自动睡眠。

如果地址列表包含虚拟网卡，请用 `ipconfig` 查实际 Wi-Fi/以太网的局域网 IPv4。接口默认 HTTPS 8765，可运行 `.venv\Scripts\python server.py --bind 192.168.1.8 --port 8765` 绑定指定局域网网卡。只接受 RFC1918 或本机回环 IPv4 来源；手机版只接受 RFC1918 IPv4 目标，不做公网或域名访问。

## 手机使用

1. 安装 0.4 APK，主页选择照片、视频，并设置修复、融合、强度、柔和度、帧率和原音开关。
2. 点“使用自己的电脑 GPU 处理（局域网）”。填写电脑启动窗口显示的 `https://局域网IP:8765`、完整 `Certificate SHA256` 和 `Pairing key`。指纹请通过你自己的电脑屏幕核对，避免从不可信消息中复制配对信息。
3. 点“保存配对并测试连接”。应显示 `CUDAExecutionProvider`。上传前会再次确认发送目标；网络访问仅在此电脑功能内发生，本机处理引擎不联网。
4. 先生成前 3 秒预览。上传采用 1MiB 块，可暂停后续传，电脑开始前检查整文件 SHA256。允许手机通知，以便看上传/下载状态。传输失败后点继续，会查询电脑上传位置；不会重新上传已经收到的完整前缀。
5. 上传完成后电脑独立处理，手机可退出；回来自动刷新，完成后点“下载成品到手机相册”。下载失败可重试，下载未完成的相册文件会清理；目前结果下载从头重试，不支持断点下载。
6. 当前任务参数固定，继续不会应用主页的新参数。预览完成后，请先下载，然后“删除电脑任务及素材”，再回主页按原选项上传完整任务。更换素材/参数也先删除或解除当前任务。相册成品和手机原素材不受删除影响。

电脑每完成 2 秒输入视频就原子记录分段 SHA256、目标身份和帧位置。暂停、电脑进程退出或重启后，重新启动处理端，手机点继续，最多重做一个未完成分段。任务不能自动跨模型版本续跑。电脑每次重启后不会自动处理旧任务。系统休眠时无法继续计算，醒来后检查任务状态。多脸/无脸/身份不确定帧保留原画面；整段无有效换脸会明确失败。

## 隐私与清理

- HTTPS 使用电脑本地生成的自签名证书；手机严格验证配对的 SHA256 指纹，不接受任意自签名证书，不跟随重定向，不使用明文 HTTP。
- 每个接口均验证高熵配对密钥，拒绝浏览器 Origin 和公网客户端。无第三方推理、遥测、外部素材上传或运行时模型下载。依赖/模型只在首次安装时下载。
- 电脑证书私钥、配对密钥和任务存储在 `desktop/private/`，已被 Git/打包脚本排除。请将整个软件目录放在自己的 Windows 用户目录中，限制其他账户访问，建议启用 BitLocker。文件**未做独立静态加密**；配对密钥显示在电脑终端，请勿分享截图。
- 原照片、视频、目标身份特征、分段和成品保留到手动删除任务，最多 10 个任务。手机“删除电脑任务及素材”会删除整个任务目录，运行中的任务需先暂停；普通文件删除不等于取证级安全擦除，SSD/备份仍可能保留副本。
- 手机解除关联不会删除电脑文件。若电脑不可访问或手机数据清除，请关闭电脑服务后手动清理 `desktop/private/jobs/`。若密钥泄漏，关闭服务、删除 `private/pairing.json` 再启动生成新密钥，在手机解除旧关联后重新配对；不要误删模型目录。
- 手机 INTERNET 权限用于你主动启用的电脑模式；本地引擎不使用网络。默认平台 TLS 客户端不信任系统/用户公共 CA，防止随联网权限启用的 SDK 通用网络请求；仅电脑客户端使用明确配对的证书指纹信任管理器。Android 的应用备份与设备迁移排除规则继续保护配对数据。
- 仅用于经本人授权的素材与研究；InsightFace 模型有非商业研究限制，见上级 `MODEL_LICENSES.md`。不保证遮挡、大角度、表情与人物外轮廓在所有视频中都准确。

## 故障与性能

- `CUDAExecutionProvider` 不可用：检查 GPU 驱动、VC++ 运行库和 `.venv` 的 GPU ORT 依赖；启动端明确报错，不切换 CPU。
- 显存不足：关闭游戏和其他 GPU 软件，先关闭修复或融合，重新建任务试 3 秒预览。降低视频帧率主要减少总计算量，未必降低单帧峰值显存。
- 连接失败：核对局域网 IP、专用网络防火墙、Wi-Fi 隔离及电脑是否睡眠；指纹不一致必须重新核对电脑证书，不能跳过校验。
- 速度估算：总帧数 ÷ 实测处理 fps。例如 5 分钟、10fps 有 3000 帧，若测得 5 帧/秒，推理约 10 分钟，另加上传和合成。**5 帧/秒仅为算式示例，不是 1660 的实测承诺**。
- 视频目前接受 FFmpeg 可读取的 MP4/MOV、MKV/WebM 和 AVI，照片建议 JPEG/PNG。电脑保留原音时转为 AAC，避免手机端仅支持原 AAC 的限制。输出帧率会改变，不承诺保留源视频原始帧率或无损音频。

## 开发验证

生产安装：`python -m pip install -r requirements.txt`。测试环境须单独使用 `requirements-test.txt`（CPU ORT，不能与生产 GPU 包混装），然后 `python -m pytest tests -q`。

测试覆盖认证、拒绝公网和 Origin、上传断点与完整性、参数/体积限制、持久证书、多脸身份选择、分段损坏与重启恢复，以及实际 FFmpeg 的 2.2 秒视频分段暂停续跑、帧数和 AAC 音轨保留。`smoke.py` 仅在明确开发测试时使用 CPU 跑真实五网络参考图片，不是生产回退路径；GPU 速度和 Windows 安装仍需在你的电脑验收。

本次云端验证：APK 构建/签名/静态检查、23 项 Android JVM 测试、11 项电脑端测试通过；真实五网络 CPU 参考图片和 0.4 秒/2 帧神经视频处理通过。另提供 `PcNetworkSelfTest`，复用轻量 `codec-test-app`（`-PcodecTests=true -PnetworkTestRunner=com.localface.PcNetworkSelfTest`）验证手机证书校验、配对、续传、下载和默认 TLS 限制；本次 Android 软件模拟器的包管理服务崩溃，测试 APK 未安装成功，**未将这些 Android 联调检查计为通过**。详细范围见 [验证记录](../validation/pc-build.json)。

### 处理失败诊断更新

旧版的“请检查显存、模型、FFmpeg 和空间”隐藏了实际异常，不能据此断定显存不足。新版手机提示包含失败阶段（检测/身份/swap/修复/分割/解码/合成）和错误类别；电脑终端打印完整 traceback，并保存至 `private/jobs/<任务编号>/error.log`。FFprobe、解码、编码、合成的原生错误分别保存在同目录的 `probe.log`、`decode.log`、`encode.log`、`mux.log`，只在运行到相应阶段时生成。日志留在自己的电脑，删除任务时一并删除。分享排错信息前请检查个人路径和元数据，勿分享配对密钥。

更新时关闭电脑服务，从最新 `LocalFace-PC` 包中复制 `LocalFace/desktop` 内的源码覆盖旧目录同名文件，保留原 `.venv` 和 `private`；不需要重新运行 setup 或 prepare，不需要更新手机 APK。重启 `start-windows.bat` 后重新运行 3 秒预览，将电脑窗口末尾的 traceback 用于定位实际故障。此更新修复诊断信息缺失，不代表未取得日志的 GPU 故障已经解决。

### PC FP32 精度与 cuDNN 子库更新

本次用户日志中 FP16 换脸输出出现 NaN/Inf，可能与 GPU 半精度数值计算有关。电脑端现在使用官方原始 FP32 身份和换脸网络，手机仍使用原 FP16 资产。原始权重已由初次 prepare 缓存在 `private/cache`，不需重新下载。在旧版电脑目录覆盖最新源码后，关闭旧服务，执行 `.venv\Scripts\python.exe upgrade_precision.py`；它验证两个原始文件 SHA256，复制到 models，校验完成后原子更新清单。旧文件保留，不删除用户数据，建议额外预留约 1 GB 磁盘空间。原 FP16 清单的任务需删除并重新创建，不能沿用旧模型分段。首次全新 prepare 也会自动完成 FP32 准备。

启动时自动将当前虚拟环境 NVIDIA 包内含 DLL 的目录加入进程 PATH，并持有 Windows DLL 搜索目录句柄，以便 cuDNN 延迟加载引擎子库。不再需要每次手动设置 PATH。若仍有 NaN/Inf，程序继续拒绝无效结果并记录错误，不把坏帧当作成功。FP32 是针对半精度数值问题的修复措施，本云端仅验证 CPU 有限输出，实际 1660 CUDA 效果与显存占用需现场复测。

### cuDNN 执行方案兼容模式

对于 `HEURISTIC_QUERY_FAILED`，CUDA 配置改用 `cudnn_conv_algo_search=DEFAULT` 并禁用 TF32。根据 ONNX Runtime v1.21.1 的 `cuda/nn/conv.cc`，DEFAULT 对应 cuDNN Frontend FALLBACK 执行方案，避开原 HEURISTIC 使用的模式 A。这仍然是 GPU 卷积，不是转 CPU；控制台可能提示 Fallback mode / May be extremely slow，兼容性优先且可能降低速度。无需更新依赖或模型，关闭旧服务并更新 engine.py 后重试。没有 NVIDIA 显卡的云端不能验证是否解决具体 1660/cuDNN 9.27 组合问题，若继续失败需保留新的原生错误。
