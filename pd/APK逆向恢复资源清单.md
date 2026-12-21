# Thru3D Media Player — 官方 APK 逆向恢复资源清单

> 生成日期：2026-12-21  
> 用途：记录为完成 Quest 3 本地编译（v0.20.6 / versionCode 182），从用户自有 Meta Quest 3 头显中的官方安装包提取并恢复的全部缺失资源。  
> 所有列出的文件均已通过 **文件大小 + SHA-256** 与源 APK 内条目逐一比对一致。

---

## 1. 来源与总体统计

| 项目 | 说明 |
| --- | --- |
| 来源设备 | Meta Quest 3（ADB 设备号 `2G0YC1ZF7L0FS9`） |
| 来源应用 | `com.thru3d.quest` v0.20.5（头显中已安装的官方版本） |
| 本地备份 | `build/device-apk/Thru3D-QUEST-0.20.5-official.apk`（980,556,010 字节，约 935.2 MiB） |
| APK 内部结构 | 3,311 个文件条目，解压后共约 1,413.7 MiB |
| 提取原因 | 公开 GitHub 仓库移除了私有 AI 模型、定制 MPV 原生库及部分大型 Godot 二进制场景/纹理，仅保留代码与配置 |

**恢复规模汇总：**

1. **非 Godot 资源（AI 模型、原生库、提取器等）**：共 **75 个文件**，**768,916,425 字节（约 733.6 MiB）**，全部与 APK 字节级一致。
2. **Godot 工程资源（`app/godot/`）**：共 **1,097 个文件**与 APK 一致（约 379.5 MiB）。其中 **768 个文件（约 375.5 MiB）** 为公开仓库未包含、从 APK 恢复的未跟踪文件（含 417 个 `.godot/imported/` 缓存文件，以及 543 + 38 个项目资源文件）。
3. **最终 APK 打包补回**：针对 Godot 4.7.2 导出时因缺少源文件（`.glb` / `.png` / `.ogg`）而跳过的孤立导入项，向 `Thru3D-QUEST-0.20.6-debug.apk` 重新注入了 **566 个二进制资源条目**（565 个 `.import` / `.godot/imported/*` + 1 个 `christmas_cabin/gifts.scn`）。
4. **导出场景 `room.scn` 与 UID 映射表修复（解决圣诞小屋黑屏）**：
   - **场景资源被剥离**：由于本地 `.godot` 编辑器缓存不完整，Godot 4.7.2 在 `--export-debug` 时把 `christmas_cabin/room.tscn` 中的 6 个 `.res` 网格和 9 张纹理误判为无效并剥离（导出的 `.godot/exported/133200997/export-...-room.scn` 从 6,999 字节缩至 2,722 字节，`MeshInstance3D.mesh` 全为 `null`），导致真机运行 `cabin.gd:47` 报 `get_surface_count` 空指针并黑屏。已从 `Thru3D-QUEST-0.20.5-official.apk` 恢复完整的 `room.scn`（18 个外部引用完整）。
   - **UID 映射表重建**：用 Godot 4.7.2 扫描全部 419 个 `.import` 重新生成 `assets/.godot/uid_cache.bin`（65,302 字节），经 `ResourceUID.has_id()` 逐一验证覆盖率达 100%（包含 `winter_village.webp` 等 `uid://bl1xgthjptp7`）。

---

## 2. AI 模型清单（从 APK 提取）

### 2.1 旁白 / 语音合成（Narration：MOSS-TTS + 声音克隆 + VAD）
- **存放目录**：`models/narration/`
- **规模**：27 个文件，共约 **406.52 MiB**
- **用途**：应用内文本朗读、旁白生成与声音克隆（`Prepare-NarrationModels.ps1` 校验对象）。

| 子目录 / 文件 | 说明 |
| --- | --- |
| `moss-nano-int8-recovery-20261018/MOSS-TTS-Nano-100M-ONNX/` | MOSS-TTS 100M int8 量化 ONNX 模型（9 个文件）：`moss_tts_prefill.onnx`、`moss_tts_decode_step.onnx`、`moss_tts_extend.onnx`、`moss_tts_local_fallback.onnx`、`moss_tts_local_fixed_sampled_frame.onnx`、`shared_weights.data`（171.1 MB）、`tokenizer.model` 及 2 个元数据 JSON |
| `moss-nano-int8-recovery-20261018/MOSS-Audio-Tokenizer-Nano-ONNX/` | 音频分词器解码器（3 个文件）：`moss_audio_tokenizer_decode_step.onnx`、`shared_weights.data`（12.5 MB）、`codec_browser_onnx_meta.json` |
| `moss-nano-int8-kv-penalty-20261204/` | 上述 12 个模型文件经 `Prepare-NarrationModels.ps1` 按 `model.json` 清单复制/校验到 0.20.6 使用的目录 |
| `moss-nano-reference-ceff0d0749bf/` | 声音克隆参考音频编码器（2 个文件，约 43.1 MiB）：`moss_audio_tokenizer_encode.onnx`、`moss_audio_tokenizer_encode.data` |
| `silero-vad-be95df9152c0/silero_vad.onnx` | Silero 语音活动检测模型（2.33 MB），用于旁白/听写端点检测 |

### 2.2 实时听写 / 语音识别（Listening：Moonshine）
- **存放目录**：`models/listening/`
- **规模**：16 个文件，共约 **73.96 MiB**
- **用途**：离线实时字幕/听写（`Prepare-Listening.ps1` 使用）。

| 语言 | 文件 | 大小 |
| --- | --- | --- |
| 英语（`en/`，8 个文件） | `adapter.ort`、`cross_kv.ort`、`decoder_kv.ort`（32.6 MB）、`encoder.ort`、`frontend.model.ort`、`frontend.weights.ort`、`streaming_config.json`、`tokenizer.bin` | 约 43.15 MiB |
| 日语（`ja/`，8 个文件） | 同上 8 个文件（`decoder_kv.ort` 为 19.7 MB） | 约 30.82 MiB |

### 2.3 视频 / 照片深度估计（Depth MNN）
- **存放目录**：`android/player-plugin/src/main/assets/depth-mnn/`
- **规模**：8 个文件，共约 **137.67 MiB**
- **用途**：2D 转 3D 视频/全景/照片深度估计。

| 文件 | 模型说明 |
| --- | --- |
| `depth_compat.mnn`、`depth_cpu.mnn` | ZipDepth 视频深度模型（FP16 OpenCL / CPU 兼容版） |
| `pano_depth.mnn`、`pano_depth_vulkan.mnn` | DA360 全景深度估计模型 |
| `photo_depth.mnn`、`photo_fast.mnn` | DepthAnythingV2 照片深度估计模型 |
| `LICENSE-DA360.txt`、`LICENSE-DepthAnythingV2-Small.txt` | 对应开源许可证 |

### 2.4 视频实时抠图（RVM MNN）
- **存放目录**：`android/player-plugin/src/main/assets/rvm-mnn/`
- **规模**：3 个文件，共约 **21.57 MiB**
- **文件**：`rvm.mnn`、`rvm_lite.mnn`（Robust Video Matting 人像抠图模型）、`RVM_GPL-3.0.txt`

### 2.5 日漫 OCR（Comic Japanese）
- **存放目录**：`models/comic-ocr/v6-small/`
- **规模**：3 个文件，共约 **31.45 MiB**
- **文件**：
  - `manga_det_v0.2.onnx`（1.82 MB，漫画文本区域检测）
  - `multi_PP-OCRv6_det_small.onnx`（9.93 MB，多语种文本检测）
  - `multi_PP-OCRv6_rec_small.onnx`（21.23 MB，多语种文本识别）

### 2.6 文本保护检测（Text Protection）
- **文件**：`models/text-protection/v6-tiny/multi_PP-OCRv6_det_tiny.onnx`（1.74 MiB）

### 2.7 拍照扫描分割模型（Photo-Scan）
- **文件**：`build/object-scan/production/assets/photo-scan/u2netp.onnx`（4.36 MiB，U²-Net 轻量级显著性目标分割模型）
- **配套内核**：`build/object-scan/production/assets/photo-scan/fit.cl`（9 KB，OpenCL 拟合内核源码）

---

## 3. 原生动态库（.so）与运行时组件

### 3.1 定制 MPV / FFmpeg 播放器库（8 个 .so，共约 30.36 MiB）
- **备份目录**：`build/device-apk/mpv-libs/`
- **构建部署目录**：`android/player-plugin/src/main/jniLibs/arm64-v8a/`
- **说明**：项目定制编译的 MPV 与 FFmpeg 库（公开仓库不提供预编译产物）。

| 文件 | 大小（字节） |
| --- | --- |
| `libmpv.so` | 8,281,176 |
| `libavcodec.so` | 12,573,784 |
| `libavformat.so` | 4,577,552 |
| `libavfilter.so` | 4,303,712 |
| `libswscale.so` | 1,246,744 |
| `libavutil.so` | 740,456 |
| `libswresample.so` | 100,784 |
| `libavdevice.so` | 9,296 |

### 3.2 拍照扫描原生库（2 个 .so）
- **部署目录**：`build/object-scan/production/jni/arm64-v8a/`（由 `research/object_scan/android/prepare_runtime.py` 提取并校验）
  - `libopencv_java4.so`：23,465,088 字节（OpenCV 4 Android 运行时）
  - `libquest_photo_scan.so`：264,568 字节（Quest 拍照扫描 JNI 实现；因公开仓库缺少 `capture_jni.cpp` 源码，`native/xr-layer/CMakeLists.txt` 已配置为直接打包该预编译库）

### 3.3 WebVideo 在线视频提取器
- **文件**：`build/web-video/yt-dlp.zip`（3,073,138 字节，约 2.93 MiB）
- **SHA-256**：`e5e36eda175ae4e0f747d2609c0eba4b99bf775e83b994adc07d538e88c6827d`（与 `Prepare-WebVideo.ps1` 固定哈希完全一致）

---

## 4. Godot 3D 场景与二进制资源（`app/godot/`）

公开仓库保留了 GDScript 源码、`.gdshader` 着色器和部分配置文件，但剥离了大型场景、纹理、音频及其导入产物。从 APK 恢复的 Godot 资源按类型统计如下：

| 类型 / 目录 | 文件数 | 体积 | 内容说明 |
| --- | --- | --- | --- |
| `.godot/imported/*.ctex` | 257 | 224.91 MiB | Godot 导入后的压缩纹理（影院墙面、海滩地形、魔法小屋等贴图） |
| `.godot/imported/*.oggvorbisstr` | 79 | 66.21 MiB | 导入后的 OGG Vorbis 音频流（环境音乐、烟花/生物音效等） |
| `.godot/imported/*.scn` | 20 | 39.32 MiB | 导入后的二进制 3D 场景（GLB 模型转换产物） |
| `.godot/imported/*.sample` | 56 | 3.37 MiB | 导入后的短音效采样 |
| `data/experience.dat` | 1 | 15.63 MiB | 内置主体验/大厅场景数据包（由 `scripts/builtin_experience.gd` 以 ZIP 形式加载） |
| `environments/magic_cottage/` | 247 | 13.83 MiB | 魔法小屋 3D 环境场景及导入配置 |
| `environments/beach_v3/` | 18 | 8.06 MiB | 海滩 v3 环境资源 |
| `environments/private_beach/` | 41 | 2.01 MiB | 私人海滩环境（含导航/布局包 `beach_bundle.res`，1.77 MB） |
| `environments/christmas_cabin/` | 19 | 1.11 MiB | 圣诞小屋环境（含运行时加载的礼物目录 `gifts.scn`） |
| 四大影院（`grand_cinema`、`scope_cinema`、`studio_cinema`、`vhs_cinema`）及 `cinema_materials` | 42 | 0.46 MiB | 影院网格、材质 `.import`、导航与清单一（贴图主体在 `.ctex` 中） |
| `assets/audio/` | 14 | 0.02 MiB | 12 首环境音乐（晨曦、远山城市、森林风、细雨、云漫步、山涧、海浪、时光、夏夜、微风、星眠、云海）的 `.ogg.import` 及 `provenance.json`、`CREDITS.txt` |
| 其他（`input/`、`i18n/`、`assets/wands/`、`provider-icons/`、`models/controllers/`、`backgrounds/`） | — | — | 输入映射、多语言词条、魔法棒资源、网盘/服务商图标、手柄配置与背景预览 |

> **打包说明**：由于公开仓库缺少上述资源对应的原始 `.glb` / `.png` / `.ogg` 源文件，Godot 4.7.2 执行 `--export-debug` 时会将 565 个 `.import` / `.godot/imported/*` 及 `gifts.scn` 视为孤立文件而跳过。最终通过 `patch_apk_imports.py` 将这 566 个经 SHA-256 核验的条目从 `Thru3D-QUEST-0.20.5-official.apk` 注入新 APK，并重新执行 `zipalign -P 16` 与 Debug 签名，通过了全部 `Assert-*Packaged.ps1` 校验。

---

## 5. 非 APK 来源的组件（避免混淆）

以下组件**不是**从 APK 逆向提取的，而是通过官方脚本下载或在本地重新编译生成：

- **AirPlay 加密库 `libcrypto.a`**：在 WSL Ubuntu 中使用 OpenSSL 3.5.9 源码交叉编译（`build_openssl_wsl.sh`）。
- **本地推理与系统库**：MNN `libMNN.a`、ncnn、Moonshine `libmoonshine.so`、WebBrowser GeckoView 运行时、OpenList `cloudcore.aar`（Go 编译）。
- **单元测试视频夹具**：`android/player-plugin/src/test/resources/spherical/*`（公开仓库缺失，由 `gen_spherical_fixtures.py` 按解析器规范合成最小 MP4/WebM 头）。
- **工具链**：JDK 17、Android SDK/NDK r29、CMake 3.31.6、Gradle 9.5.0、PowerShell 7.4.6、Godot 4.7.2 导出模板（均存放于 D 盘 `D:\DevCache\thru3d-toolchain`）。

---

## 6. 校验与复现脚本

| 脚本 | 作用 |
| --- | --- |
| `research/object_scan/android/prepare_runtime.py` | 拍照扫描运行时提取、SHA-256 校验及 `--verify-apk` 包内检查 |
| `tools/environment/Prepare-NarrationModels.ps1` | 校验旁白 TTS / 声音克隆 / VAD 模型完整性 |
| `tools/Assert-*Packaged.ps1` | 对最终 APK 中的影院、私人海滩、图片、听写、日漫、WebVideo、AirPlay 等资源做哈希校验 |
| `D:\DevCache\thru3d-toolchain\tmp\restore_godot_assets.py` | 从 `Thru3D-QUEST-0.20.5-official.apk` 恢复缺失的 Godot 项目文件 |
| `D:\DevCache\thru3d-toolchain\tmp\patch_apk_imports.py` | 向导出的 APK 注入被 Godot 跳过的孤立二进制导入资源 |
| `D:\DevCache\thru3d-toolchain\tmp\audit_apk_recovery.py` | 扫描本地文件并与 `Thru3D-QUEST-0.20.5-official.apk` 做大小 + SHA-256 精确比对（输出 `apk_recovery_audit.json`） |

---

## 7. 合规说明

本文档及提取的文件仅用于个人在自有设备上的编译环境搭建、调试与学习研究。恢复的商业模型、纹理、音频及场景资源版权归原项目作者及相关权利方所有，请勿上传至公开仓库或进行二次分发。
