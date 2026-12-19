# FreeRDP Windows 自动构建

[English](README.md) · [下载发行版](../../releases) · [构建记录](../../actions)

使用原生 Windows x64 Runner、MSVC、Windows SDK、CMake、Ninja 和固定版本的 vcpkg 构建 [FreeRDP 官方源码](https://github.com/FreeRDP/FreeRDP)。默认上游为签名已验证的 3.34.1 标签。发行报告记录完整源码提交、构建配置和验收结果。

## 三种构建模式

| 模式 | 链接方式 | 用途 |
| --- | --- | --- |
| **Full Static Single File** | 每个客户端单独生成 EXE，使用静态 MSVC Runtime | 可单独运行 `sdl-freerdp.exe` 或 `wfreerdp.exe`。使用 WinMM 播放和录音。保留 AAD 令牌支持。 |
| **Full Portable** | 同目录提供运行时 DLL 和 WebView 登录助手 | 稳定版功能覆盖最全。支持 SDL3 音频和交互式 WebView 登录。 |
| **Experimental** | 沿用便携目录，单独预发行 | 启用官方 AV1、AV2、HEVC、Azure GFX、FFmpeg 硬件接口、OpenCL、UDP Multitransport 和更多音频格式。 |

上游仍提供传统 Windows 客户端时，构建会同时生成两个客户端。上游已将传统客户端标记为缺少维护，日常可优先使用 SDL3。

## 功能矩阵

下表描述构建配置。发行中的 `buildconfig-*.json` 以实际二进制为准，区分本地运行测试和需要远端或硬件的功能。

| 功能 | Static | Portable | Experimental |
| --- | --- | --- | --- |
| GFX、AVC420、AVC444、AVC444v2、RemoteFX、Progressive | ✓ | ✓ | ✓ |
| FFmpeg、OpenH264、Windows Media Foundation、libyuv、SWScale | ✓ | ✓ | ✓ |
| WinMM 播放和麦克风、FFmpeg AAC 与 Opus | ✓ | ✓ | ✓ |
| SDL3 音频 | 使用 WinMM | ✓ | ✓ |
| PNG、JPEG、WebP、SDL 图片、内嵌 Open Sans | ✓ | ✓ | ✓ |
| 运行时选择 SSE、AVX2 等 SIMD 路径 | ✓ | ✓ | ✓ |
| 动态分辨率、多显示器、缩放、全屏与输入 | 随上游客户端 | 随上游客户端 | 随上游客户端 |
| 文本剪贴板、传统客户端原生文件剪贴板 | ✓ | ✓ | ✓ |
| 磁盘及热插拔、USB、打印机、智能卡 | ✓ | ✓ | ✓ |
| RAIL、动态通道、Gateway、TLS、NLA、CredSSP、SSPI | ✓ | ✓ | ✓ |
| AAD / Entra 令牌 | ✓ | ✓ | ✓ |
| WebView2 交互式认证 | 需要独立助手 | ✓ | ✓ |
| AV1（libaom 与 dav1d）、AV2（AVM 含 4:4:4）、HEVC、Azure GFX | — | — | ✓ |
| FFmpeg 硬件接口、OpenCL、客户端 UDP、实验性 DSP | — | — | ✓ |

上游缩放代码优先选择 SWScale，本项目沿用该选择。官方 libyuv port 在 MSVC 下省略其汇编优化。AVM 沿用上游 CI 的配置，关闭依赖 TensorFlow Lite 的编码器搜索优化选项。[libyuv 的 MSVC 限制](https://github.com/microsoft/vcpkg/issues/28446) · [AVM 构建配置](https://github.com/AOMediaCodec/avm/blob/966a7d7cd6fcf60360caf5dc413b2aeeb65e144d/.github/workflows/common-builds-reusable.yaml)

稳定版的 FFmpeg DSP 会过滤部分编码，实验版启用可用的 GSM-MS 解码。FFmpeg 库包含 MP3，当前 FreeRDP 的 FFmpeg DSP 源码没有将 RDP MP3 映射到该解码器。Windows 摄像头通道支持向远端提供 FFmpeg 视频文件，上游暂无原生 Windows 摄像头采集后端。

上游在 Windows 上禁用串口和并口重定向。USB 需要合适的设备和 Windows 驱动。原生 SSPI 提供 Windows Kerberos。Media Foundation 和硬件加速需要对应系统组件和驱动。GPU 实际解码、认证、DPI 和多显示器交互、远端音频与剪贴板传输取决于具体环境。RDPDR 回归测试在本地检查重复和重叠的通道生命周期，实际服务器重定向需要独立验收。 [上游编译说明](https://github.com/FreeRDP/FreeRDP/wiki/Compilation)

上游仍在跟踪 Windows SDL 文件剪贴板兼容性和启动时显示探测闪屏。 [文件剪贴板 Issue](https://github.com/FreeRDP/FreeRDP/issues/14341) · [显示探测 Issue](https://github.com/FreeRDP/FreeRDP/issues/14313)

## 下载和运行

支持 64 位 Windows 10 / 11。Windows N 版可能需要 Media Feature Pack。便携版的 Entra 交互登录需要 Microsoft Edge WebView2 Evergreen Runtime。

解压后，在同一目录中保留客户端、DLL、登录助手、许可证和说明文件。静态版的两个 EXE 可以各自放在空目录运行。

```powershell
.\sdl-freerdp.exe /help
.\sdl-freerdp.exe /buildconfig
.\sdl-freerdp.exe /v:rdp.example.org /u:username /gfx:AVC444 +dynamic-resolution +clipboard
```

传统客户端可用 `wfreerdp.exe` 执行相同命令。请沿用客户端的常规证书校验。

```powershell
Get-FileHash .\freerdp-3.34.1-windows-x64-static.zip -Algorithm SHA256
Select-String -Path .\SHA256SUMS.txt -Pattern 'freerdp-3.34.1-windows-x64-static.zip'
```

若报告记录了 Artifact Attestation，可用支持 GitHub 来源证明的 Sigstore 验证工具核对预期仓库和工作流身份。私有仓库须由支持该功能的 GitHub Enterprise Cloud 计划提供。其他私有仓库仍有 SHA256、上游提交、CI 构建记录和运行日志。来源证明记录产物的构建过程，与 Windows EXE 的代码签名用途不同。 [GitHub 来源证明说明](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations)

本项目使用 LGPL 2.1 或更新版本的 FFmpeg 库。发行附带对应源码、补丁、配置和静态重新链接材料。其他许可证和编解码器专利事项见发行 ZIP 内说明。 [FFmpeg 许可证说明](https://ffmpeg.org/legal.html)

## 维护

- 在 **Build FreeRDP for Windows** 中选择模式、正式版本、官方 `master` 或提交。当前构建配置的基线为 3.34.1。手动触发默认只生成 Actions 产物。稳定发行需要两个稳定模式通过验证。
- 构建官方 3.31.1 时，填写 `3.31.1`，选择 `stable` 并关闭 `publish`，再从 Actions 运行页下载 `client-static` 和 `client-portable`。此配置使用 WinMM 音频、FFmpeg 和 OpenH264，Portable 使用进程内 WebView。报告记录旧版 RDPDR 重连测试失败。该标签的 Media Foundation 解码器存在编译错误，编码器尚未实现。 [上游编译修复](https://github.com/FreeRDP/FreeRDP/pull/13389) · [编码器状态修复](https://github.com/FreeRDP/FreeRDP/commit/c3f45e48181dcf7658faef7abfba99442b0cae5b)
- `main` 上的构建变更会触发验证和缺失发行的发布。PR 以只读权限验证。定时任务检查上游 Latest，同一配置对已尝试版本不会持续重编，失败可以手动重跑。
- 依赖更新通过 PR 审核。更新 `config/versions.json`、`vcpkg.json` 和相关 triplet 后，检查构建配置、对应源码、许可证和静态重新链接。已有 Release 会保留。
- Windows Runner 镜像更新后，Runner 系列、工具版本和 triplet 一致时可恢复 vcpkg 缓存。Experimental 也可恢复 Portable 缓存。vcpkg 会逐包核验 ABI。缓存按 GitHub 规则在连续七天未访问后自然过期，冷编译按依赖锁定版本构建。
- 本地需 Visual Studio C++ 工具、PowerShell 7、Git、Python 3.11+、CMake 3.26+ 和 Ninja。FFmpeg port 要求输出目录路径不含空格。

```powershell
pwsh -File scripts/build.ps1 -Mode static
pwsh -File scripts/package.ps1 -Mode static
```

Windows CI 构建上游编解码、显示、剪贴板、WinPR 工具和客户端测试程序。WinPR 独立的 `TestPath` 测试在 Windows DLL 构建中无法链接已弃用的 `PathCchFindExtensionA`，未列入验收测试。vcpkg port 的未用变量提示保留在依赖日志中。FreeRDP 配置日志保留可选 Cairo、systemd、V4L 探测和 GNU 编译器选项探测的结果。

Experimental 在 GitHub 托管的 Windows Runner 上使用 FreeRDP 的软件解码配置运行测试。原生探针核验 FFmpeg 硬件接口已编译，HEVC 4:2:0 和 4:4:4 的像素比对测试必须通过。HEVC 编码往返测试有独立报告。3.35.0 的 Media Foundation 后端会将 HEVC 编码请求交给 H.264 编码器，导致 HEVC 码流检查失败。 [FreeRDP 3.35.0 的 Media Foundation 源码](https://github.com/FreeRDP/FreeRDP/blob/3.35.0/libfreerdp/codec/h264_mf.c#L2021-L2036)

构建日志位于 `out/<mode>/logs/`，产物位于 `out/<mode>/dist/`。满足条件的私有 Enterprise Cloud 仓库可设置 Actions 变量 `ENABLE_PRIVATE_ATTESTATIONS=true`。
