# tools 目录工具说明文档

> 项目：Thru3D Media Player（Hawa Player）—— 基于 Godot 的 VR 媒体播放器，目标平台为 Quest / PICO 等 Android 一体机和 Windows PCVR（OpenXR）。
> 本文档对应仓库根目录下的 `tools/`，共约 **530+ 个文件**，按职责分为构建、测试、环境准备、资源生成、模型转换等几大类。

---

## 一、目录概览

| 类别 | 位置 | 文件数（约） | 说明 |
| --- | --- | --- | --- |
| 主构建 / 验证脚本 | `tools/*.ps1` | 30+ | 构建播放器、打包断言、APK/渲染桥验证 |
| 主测试脚本 | `tools/Test-*` | 140+ | 单元 / 宿主 / 设备三层测试入口 |
| 环境与工具链 | `tools/environment/` | 89 | JDK/SDK/NDK 激活、第三方运行时准备 |
| 场景资源生成 | `tools/cinema/`、`magic_cottage/`、`christmas_cabin/`、`wands/`、`screen_styles/` | 140+ | 影院、魔法小屋、圣诞小屋、魔杖等场景的建模/贴图/打包 |
| PCVR 桌面端 | `tools/pcvr/` | 44 | Windows 版工程组装、对等性检查、基准测试 |
| 网页视频桌面端探测 | `tools/web-video-desktop/` | 10 | B 站/抖音/爱奇艺/优酷等桌面端请求追踪脚本 |
| AI 模型处理 | `tools/models/`、`mnn/`、`moonshine/`、`frame_interp/` | 23 | RVM 抠像、深度估计、narration 模型转换 |
| 媒体测试夹具 | `tools/media/`、`fixtures/` | 27 | MP4/MKV/ISO 等格式测试样本生成与检查 |
| 资源恢复 | `tools/recovery/` | 6 | APK 逆向恢复资源迁移 |
| 其他专用 | `fonts/`、`probes/`、`geckoview/`、`anime4k/`、`scene_library/`、`tests/` | 13 | 字体、帧探针、引擎补丁、着色器等 |

技术栈分布：Python（257）、PowerShell（135）、GDScript（64）、Shell（26），辅以少量 Java / C / JS。

---

## 二、命名约定

脚本名采用 **Verb-Noun** 约定，前缀即职责：

| 前缀 | 含义 | 典型示例 |
| --- | --- | --- |
| `Build-` | 构建产物（APK、模型、运行时） | `Build-Player.ps1`、`Build-MnnAndroid.sh` |
| `Test-` | 测试入口 | `Test-Player.ps1`、`Test-MpvSubtitlesDevice.ps1` |
| `Assert-` | 打包内容断言（CI 门禁） | `Assert-CinemaPackaged.ps1` |
| `Verify-` | 产物验证 | `Verify-PlayerApk.ps1`、`Verify-RenderBridge.ps1` |
| `Prepare-` / `Import-` | 素材/工具链准备与导入 | `Prepare-MpvAndroid.ps1`、`Import-ModelAssets.ps1` |
| `Generate-` / `New-` | 生成测试夹具/样本 | `Generate-ComicFixtures.py`、`New-PipDeviceMedia.py` |
| `Check-` | 源码/发布合规检查 | `Check-PublicSource.py`、`check_release_notes.py` |
| `Collect-` / `Summarize-` | 证据采集与性能汇总 | `Collect-QuestEvidence.ps1`、`Summarize-VideoPipPerformance.py` |

测试脚本按运行环境再分三层：

- **无后缀**：Godot headless 单元/场景测试（如 `Test-DepthPosition.ps1`）；
- ***Host`（.sh / .ps1 / .py）**：Windows/Linux 宿主侧测试（如 `Test-UsbStorageHost.sh`）；
- ***Device`（.py / .ps1，多为 Python + ADB）**：真机设备测试（如 `Test-MpvModesDevice.ps1`）。

---

## 三、核心脚本

### 3.1 构建主入口

#### `Build-Player.ps1`（约 83 KB，核心构建脚本）

构建 Android APK 的总入口，主要参数：

| 参数 | 说明 |
| --- | --- |
| `-ToolRoot` | 工具链缓存目录，默认 `%USERPROFILE%\.cache\thru3d-toolchain`，可用环境变量 `THRU3D_TOOL_ROOT` 覆盖 |
| `-MpvCandidate` | MPV 解码器候选：`OfficialRelease` / `SourceFrame`（默认） |
| `-XrVendor` | XR 厂商：`Quest`（默认）/ `Pico` / `OpenXR` |
| `-BuildType` | `Debug`（默认）/ `Release` |
| `-ApkName` | 输出 APK 文件名 |
| `-SkipUnitTests` | 跳过单元测试（仅用于 WIP 期间的部署） |
| `-IncludeDiagnostics` | 注入诊断媒体（仅专用诊断包） |
| `-UsePreparedModelAssets` | 使用 `Import-ModelAssets.ps1` 导入的版本匹配模型资源 |
| `-SigningDirectory` | 指向主检出目录的签名目录（worktree 场景） |
| `-DebugApplicationId` | 调试包名变体（emulator / probe / cabinbench / drawing / pc 等） |
| `-PicoChinaStore` / `-QuestStore` | 商店渠道身份 |

#### 其他构建脚本

| 脚本 | 用途 |
| --- | --- |
| `Build-PCVR.ps1` | 构建 Windows PCVR 版 |
| `Build-MnnAndroid.sh` | 构建 MNN Android 推理运行时 |
| `Build-CinemaModel.ps1` + `Generate-CinemaModel.gd` | 生成影院 GLB 模型 |
| `Build-CinemaDesktopVideo.ps1` / `Build-CinemaLighting.ps1` | 桌面影院视频与灯光构建 |
| `environment/Build-ListeningRuntime.ps1` | 从 Moonshine 源码构建本地听写运行时（含 onnxruntime 完整性校验） |
| `environment/Build-Airplay.sh` | 构建 AirPlay 组件 |
| `environment/Build-GodotSmoke.ps1` / `Build-NativeSmoke.ps1` | Godot / 原生层冒烟构建 |

### 3.2 验证与打包断言

| 脚本 | 用途 |
| --- | --- |
| `Verify-PlayerApk.ps1` | 验证 APK 结构、签名与内容完整性 |
| `Verify-RenderBridge.ps1` | 验证 Godot 与原生渲染桥接 |
| `Verify-RvmStandalone.ps1` / `Verify-MpvCandidate.ps1` | 验证 RVM 抠像候选 / MPV 解码候选 |
| `Assert-*Packaged.ps1`（共 14 个） | CI 打包门禁：断言影院、沙滩、听书、漫画、AirPlay、旁白、网播、图片、发行渠道等功能资源确实打入 APK |
| `Assert-NarrationExcluded.ps1` | 断言旁白资源已正确排除 |
| `Assert-TextProtectionModel.ps1` / `Assert-VideoDepthModels.ps1` | 断言文本保护 / 视频深度模型打包状态 |
| `Analyze-ApkSize.py` | 免解压分析 APK 各目录压缩体积，并对比两个 APK |
| `assert_native_compression.py` | 断言原生库压缩方式合规 |

### 3.3 合规与发布检查

| 脚本 | 用途 |
| --- | --- |
| `Check-PublicSource.py` | 检查公开跟踪文件：排除私有资产、禁止路径（keystore、build、prompt 等）与凭据；通过 SHA-256 白名单放行特定的 .bin 网格缓冲、字体和第三方源码包 |
| `check_release_notes.py` + `test_release_notes.py` | 校验发布说明格式与内容 |
| `Check-WebVideoUpdate.ps1` | 检查 web-video 运行时（yt-dlp）更新 |
| `ui_theme_check.py` / `ui_theme_regression.py` / `second_ui_comparison.py` | UI 主题一致性检查与回归对比 |

---

## 四、测试体系（Test-*）

### 4.1 总入口

- `Test-Player.ps1`（约 97 KB）：播放器全量回归入口，串联图片传输、UI 主题、深度位置、场景、发行渠道、实时字幕（live interpretation / listening model / subtitle configuration / cast listening）等数十个 Godot headless 测试脚本，任一失败即抛出异常终止。

### 4.2 按功能域分类

| 功能域 | 代表脚本 |
| --- | --- |
| **视频播放 / MPV** | `Test-MpvGodotOwner.ps1`、`Test-MpvMotion.ps1`、`Test-MpvSubtitles`（.ps1/Device）、`Test-MpvModesDevice.ps1`、`Test-MpvReopenDevice.py`、`Test-MpvSeekHoldDevice.py`、`Test-MpvSeekTimelineDevice.py` |
| **3D / 深度** | `Test-DepthPosition/Stabilizer/StrengthDevice/Subtitles`、`Assert-VideoDepthModels`、`Test-PanoStereo`、`Test-StereoPassthrough/Viewing`、`Test-VrPassthrough` |
| **图片** | `Test-ImageFormats`（.py/Host.sh）、`Test-LargeImageFormats.py`、`Test-HdrPhotos.py`、`Test-TiffPhotos.py`、`Test-PhotoCacheDevice.py`、`Test-PhotoDepth`（.ps1/Device）、`Test-PhotoSpatial`、`Test-PhotoStereoRotation.py`、`Test-SpatialPhotos.py`、`Test-EmbeddedCover`（.ps1/Host.sh） |
| **画中画（PiP）** | `Test-PipClip`、`Test-PipScreenshot`（.py/Host.sh）、`Test-VideoPip`（.ps1/Device）、`Test-VideoPipImagesDevice.py`、`Test-VideoPipMatrix.py`、`Test-PipAtlasGpu.py`、`Test-PipFeatherGpu.py` |
| **影院 / 场景** | `Test-CinemaPlayer/Prototype/Desktop/Placement/BuildGate`、`Test-Scenery` |
| **投屏 / 网络播放** | `Test-Airplay`、`Test-DlnaReceiver`、`Test-CastListeningNetworkHost`（.ps1/sh）、`Test-ExternalVideoOpen`、`Test-ExternalUriDevice.py`、`Test-FilenamePassthrough` |
| **网页视频** | `Test-BilibiliDesktop.py`（24 KB）、`Test-DouyinDesktop.py`（39 KB）、`Prepare-WebVideoDesktopProbe.ps1`、`Test-WebLoginViewport.py`、`Test-WebBrowserDepthGpu.py`、`Test-WebNetworkCapture`、`Test-WebBookmarkShare` |
| **阅读（漫画/PDF/书籍）** | `Test-ComicReaderDevice.py`、`Test-ComicReaderHost.py`、`Test-PdfReading`、`Test-PdfCloudProviders`、`Test-ReaderCacheStress.py` |
| **音频 / 听书 / 语音** | `Test-Listening`（.ps1/Host/ControllerHost/ReaderHost/SegmentHost/ThroughputHost）、`Test-SenseVoiceHost.sh`、`Test-VoiceClone`（.ps1/Host.sh）、`Test-VoiceScanHost.sh`、`Test-MpvAudio`、`Test-GuangyaCore/CloudCore` |
| **字幕** | `Test-FlatSubtitleLayers`、`Test-SmbSubtitlesDevice.py`、`Test-DepthSubtitles`、`Test-SystemSearchInput` |
| **系统 / 设备** | `Test-AndroidHostGuard.py`、`Test-QuestDiagnostics.ps1`（18 KB）、`Test-LocalAccessDevice.py`、`Test-LocalSelectionDevice.py`、`Test-UsbStorageHost.sh`、`Test-PicoControllerModels`、`Test-PicoEmulatorEgl` |
| **采集 / 录制** | `Test-LiveCapture`（.py/Device.py/Host.sh）、`Test-OriginalCapture`、`Test-OriginalFrame`（.py/Host.sh）、`Test-OriginalClipCancel` |
| **账户 / 授权** | `Test-AccountUi`、`Test-LicenseCatalog.py` |
| **性能** | `Test-FrameGpuTiming`、`Summarize-VideoPipPerformance.py`、`compare_rvm_phase_perf.py`、`compare_rvm_resident_perf.py` |

### 4.3 配套辅助

- `Collect-QuestEvidence.ps1`：采集 Quest 设备诊断证据（日志、截图）。
- `Test-GodotBuildGate.ps1` / `Test-CinemaBuildGate.ps1`：Godot 工程 / 影院资源的构建门禁。

---

## 五、子目录详解

### 5.1 `environment/` —— 构建环境与第三方运行时（89 个文件）

- **入口**：`Activate-QuestEnvironment.ps1`——激活构建环境，设置 `JAVA_HOME`（JDK 17）、`ANDROID_HOME`、`ANDROID_NDK_HOME`（NDK 29）、`GRADLE_USER_HOME`、ncnn 路径等。几乎所有 PS1 脚本都先调用它。
- **Prepare-* 系列**：下载并校验（字节数 + SHA-256）各第三方运行时——`Prepare-MpvAndroid`（MPV 解码器，校验 live-capture 补丁与 MVC 解码器源码哈希）、`Prepare-WebVideo`（yt-dlp）、`Prepare-Listening/NarrationModels`（Moonshine 听写模型）、`Prepare-VoiceCloneModels`、`Prepare-TextProtection`、`Prepare-WebBrowserToolchain`、`Prepare-AndroidSigning/ReleaseSigning/DebugSigning`（签名）、`Prepare-Airplay`、`Prepare-OpenList` 等。
- `environment/godot/`：Godot 引擎相关补丁（OvrConfigChooser.java、layer_extensions.gdextension、yvr_bindings）。

### 5.2 `models/` —— AI 模型转换管线（19 个文件）

围绕 **RVM（Robust Video Matting，视频抠像）** 与 **深度估计** 模型：

| 脚本 | 用途 |
| --- | --- |
| `convert_rvm.py` | 冻结完整 RVM recurrent 配置，产出未验证的 ncnn 候选 |
| `freeze_rvm_shape.py` | 固定输入形状 |
| `specialize_rvm_ratio_one.py` | 生成 ratio=1 上游分支 ONNX（跳过 refiner） |
| `fuse_rvm_graph.py` | 融合图：移除 elementwise/copy 节点（Quest 3 上 37.8→29.3 ms/立体帧对） |
| `prepare_rvm_mnn.py` | 构建 Quest OpenCL 后端的单一动态形状 MNN 模型（零拷贝 RGBA8 AHardwareBuffer） |
| `prepare_rvm_assets.py` + `Prepare-RvmCandidate/Reference.ps1` | 准备/校验 RVM 资产 |
| `distill_rvm_decoder.py` / `slim_rvm_decoder.py` / `pad_rvm_channels.py` | 解码器蒸馏 / 瘦身 / 通道填充 |
| `zipdepth_mobile.py` / `prepare_zipdepth_mnn.py` | ZipDepth 移动端深度模型准备 |
| `export_pano_depth_onnx.py` / `prepare_pano_depth_mnn.py` / `prepare_depth_mnn.py` / `preview_depth_sbs.py` / `simulate_depth_sbs.py` | 全景深度模型导出 / 预览 / 仿真 |
| `optimize_narration_kv.py` | narration 模型 KV 缓存优化 |

相关补丁：`mnn/patch_mnn_vrpp.py`（MNN VR++ 补丁）、`moonshine/patch_runtime.py`（Moonshine 运行时补丁）。

### 5.3 `media/` + `fixtures/` —— 媒体测试夹具

- **生成**：`generate_mp03/mp06/mp07_fixture*.py`、`Generate-ImageFixtures.py`、`Generate-MusicFormatFixtures.ps1`、`prepare_sky_background.py`、`prepare_background_previews.py`。
- **检查**：`inspect_mp4_layout.py`（只读解析 MP4 索引，报告网络寻址风险）、`verify_sidecar_subtitle_formats.py`。
- **宿主测试**：蓝光 ISO / DVD ISO / MKV MVC / TS MVC / FS3D / 多剪辑 MVC / 光盘预检 等 Host 测试。
- `fixtures/`：全景图下载（`download_panoramas.py`）、HDR 照片服务（`serve_hdr_photos.py`）。

### 5.4 场景资源生成（Godot + Python）

| 目录 | 场景 | 内容 |
| --- | --- | --- |
| `cinema/` | 影院 | `build_hall.py`、`build_modern_halls.py`、`build_vhs_room.py`、`seat_model.py`、`light_atlas.py`、`speaker_grille.py`、贴图准备与采样 |
| `magic_cottage/` | 巫师小屋（105 文件，最大场景） | `build_hall.py`、`hall_mesh.py`、`bake_*.gd/py`（烘焙皮肤/音效/植被/海光）、`render_*.gd`（渲染 gallery/playback/spells 等视图）、`concepts/` |
| `christmas_cabin/` | 圣诞小屋 | `build_interior/decor/gifts.py`、`garlands.py`、`weave_rug.py`、`carol.py`、GDScript 测试与打包 |
| `wands/` | 魔杖 | `build_wands.py` + `render_wands.gd`、`render_wand_menus.gd`、`pack_wands.gd` |
| `screen_styles/` | 屏幕样式 | `Render-WalnutTuner.ps1`、`render_tv.gd`、`render_light.gd` |
| `scene_library/` | 场景库 | `test_gallery.py` |

这些脚本大量使用 Blender 风格的 Python API 与 Godot headless 脚本（`.gd`）生成 GLB 网格、贴图和光照图，再用 `pack_*.gd` 打包进项目。

### 5.5 `pcvr/` —— Windows PCVR 版（44 个文件）

- `stage.py`：组装一次性 Windows 工程（**绝不原地修补共享文件**），配合 `isolation.py`（检出隔离）、`flat.py`（着色器/脚本展平）、`portable.py`。
- `parity.py` + `parity.json`：对比 Android 桥、共享播放器与 Windows 移植的方法签名对等性（注意：签名匹配不等于设备实现已测）。
- 功能测试：`test_airplay.py`、`airplay.py`、`bluray.py`、`dvd.py`、`cloud.py`、`controllers.py`、`rooms.py`、`services.py`、`narration.py`、`inference.py`、`decoder.py`、`picture.py`、`remote(.py/_kotlin.py)` 等。
- 构建 / 夹具：`Build-Synchronized.ps1`、`New-TestMedia.ps1`、`New-BenchmarkClips.ps1`、`Test-Player.ps1`。

### 5.6 `web-video-desktop/` —— 网页视频桌面端探测（10 个文件）

桌面测试宿主专用（**非生产实现**）。`bridge.js` 是浏览器后台页，拦截 B 站 `api.bilibili.com` 的 playurl/playview 请求并把原始消息保存在有界内存中；另有 `shape.js`（响应整形）及爱奇艺、优酷、咪咕、niconico 的请求追踪/入口脚本。

### 5.7 其他专用目录

| 目录 | 用途 |
| --- | --- |
| `fonts/` | `Prepare-CjkBrackets.py`：准备 CJK 括号字体 |
| `probes/` | `OriginalFrameProbe.java`：原始帧采集探针 |
| `geckoview/` | `stage_engine.py`：GeckoView 引擎暂存 |
| `anime4k/` | `convert.py`、`reference.py`、`Generate-Anime4kGlsl.ps1`：Anime4K 画质增强着色器生成 |
| `frame_interp/` | `harness.py`、`test_overlays.py`：帧插值测试 |
| `recovery/` | APK 逆向恢复资产提取与引用迁移（`Extract-RecoveredAssets.py`、`Convert-RecoveredGodotAssets.*`、`Migrate-AssetReferences.py` + manifest/map JSON） |
| `tests/` | AirPlay 镜像/配对协议测试（Python，合成 H264 包走真实加密 TCP 传输） |

---

## 六、关键约定与安全设计

1. **工具链隔离**：所有依赖固定在 `%USERPROFILE%\.cache\thru3d-toolchain`（或 `THRU3D_TOOL_ROOT`），由 `Activate-QuestEnvironment.ps1` 统一注入环境变量，不污染系统。
2. **完整性校验**：第三方下载普遍采用「字节数 + SHA-256」双因子校验（如 `Prepare-WebVideo.ps1`、`Build-ListeningRuntime.ps1`）；模型/源码输入逐文件校验哈希后才允许构建。
3. **公共源码合规**：`Check-PublicSource.py` 禁止二进制模型、密钥、构建产物进入公开仓库，白名单仅限逐字节钉死的开源网格/字体/源码包。
4. **测试分层**：headless 单元测试（快）到 Host 宿主测试（中）再到 Device 设备测试（慢、需真机），命名后缀即运行环境。
5. **共享文件不可变**：PCVR 的 `stage.py`、web-video 的 `bridge.js` 等明确"不原地修补共享文件/生产脚本"，桌面宿主只用于测试。
6. **诊断隔离**：诊断媒体仅注入专用包（`-IncludeDiagnostics`、`.probe`/`.cabinbench` 等独立包名），常规 Debug/Release APK 不含测试资产。

---

## 七、常用命令速查

```powershell
# 激活构建环境（其他脚本的前置）
. .\tools\environment\Activate-QuestEnvironment.ps1

# 构建 Quest Debug APK（默认 SourceFrame 解码器）
.\tools\Build-Player.ps1 -XrVendor Quest -BuildType Debug

# 构建 Release 并指定输出名
.\tools\Build-Player.ps1 -BuildType Release -ApkName thru3d-release.apk

# 全量回归（Godot headless，耗时较长）
.\tools\Test-Player.ps1

# 打包合规检查
python .\tools\Check-PublicSource.py
python .\tools\Analyze-ApkSize.py build\outputs\thru3d.apk
```

---

*文档生成时间：2026-12-24。脚本行为以源码为准，本文档基于 tools/ 目录静态分析整理。*
