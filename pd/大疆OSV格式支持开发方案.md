# 大疆 OSV（Osmo 360）全景视频播放支持开发方案

> 适用版本：Thru3D Media Player v0.20.7（Godot 4.7.2 Compatibility / GLES3 + C++ OpenXR 合成层，Android libmpv 解码路径）
> 目标平台：Meta Quest 3（首选验证机）/ PICO 4 等 Android 一体机；Windows PCVR 为第二阶段
> 文档状态：待评审
> 外部参考：OpenOSV（Apache-2.0，含 docs/FORMAT.md、docs/GEOMETRY.md、docs/COLOR.md 与 proto/dvtm_osmo360.proto 格式转录，本方案多个技术点以其逆向成果为依据）

---

## 1. 背景与现状分析

### 1.1 需求描述

大疆 Osmo 360（以及 Avata 360）相机输出专有 **.OSV** 文件：一个 MP4 容器内封装 **两条 HEVC 视频轨（每镜头一条，方形画面双镜头鱼眼）+ AAC 音频轨 + protobuf 元数据轨（逐帧镜头校准 / 1000 Hz IMU / 色彩模式）**。原始 .OSV 必须用 DJI Studio / Mimo 导出后才能被普通播放器播放。

本需求旨在：

1. **直接播放 .OSV 文件**，无需先行导出转码；
2. 播放时默认进入 **360° 全景模式**（双镜头实时拼接成球面）；
3. 用户可在播放中把"相机"切换为 **VR180 模式**（只看前方 180° 半球），并可切回 360 模式；两种模式均为单眼 mono（Osmo 360 为单视点全景相机）；
4. 接缝、色彩、增稳等以文件中记录的出厂校准为准，缺失校准时用内置默认参数兜底。

### 1.2 OSV 容器格式要点（基于 OpenOSV 逆向成果）

| 项目 | 内容 |
| --- | --- |
| 容器 | ISO base media file（isom/iso2/mp41）+ DJI 私有轨；free box 内含 16 字节索引表（covr/snal/camd/dbgi 偏移） |
| 视频轨 | **两条 hvc1 HEVC Main10 轨**：trak1 = slave 镜头（stream 0），trak2 = master 镜头（stream 1）；两轨共享同一 stts/stss |
| 分辨率 | 每镜头：4K 模式 1920²、6K 模式 3000²、8K 模式 3840²（编码 3008 宽 + 4px conformance window；3 slices/图、GOP 60、无 B 帧） |
| 音频轨 | AAC-LC 48 kHz 立体声，单轨 |
| 元数据轨 | djmd "CAM meta"：每视频帧一个 protobuf 样本（ProductMeta{ClipMeta, StreamMeta, FrameMeta}，schema 见 dvtm_osmo360.proto）；另有剥离版 djmd 轨与 dbgi ISP 调参轨（可忽略）；camd 为嵌套 MP4（前 2 s 元数据 + post-roll） |
| 镜头校准 | StreamMeta.6 PanoDewarpParams：24 个 DewarpParams 槽位，常用 native_refine（1/2 号槽）；每槽含 fx, fy, cx, cy, k1..k5、14 点遮挡多边形、外参四元数 cam_extri_q（Avata 360 只写 Euler yaw/pitch/roll） |
| 色彩 | StreamMeta.4 color_mode：19 = D-Log M、9 = HLG、0 = Normal；注意 colr box **一律标 BT.709**，D-Log M 也不例外（不能信容器色彩标记） |
| IMU | ClipMeta.10 采样率（Osmo 360 为 1000 Hz）；FrameMeta.3 每帧批量 16–17 个融合姿态四元数 |
| 掉帧/VFR | 相机掉帧时 stts 写长样本；两轨同帧率同时间表；**.LRF 的时间表不可靠**（60 ms gap 写成 80 ms）；罕见 corner case：60 ms gap 后 trak2 的 IDR 可能比 trak1 晚一个样本 |
| .LRF 代理 | 同目录低分辨率代理：**单条 2048×1024 H.264 轨，双镜头左右并排（左 = slave，右 = master）** + 同样 djmd 元数据——**标准 MP4，现有管线可直接解码**，是拼接 shader 的天然测试样本 |
| 其他机型 | Avata 360 用 dvtm_AVATA360.proto，字段编号不同（外参仅 Euler、校准在 native_refine_far 3/4 槽、IMU 4 kHz、含云台/机体遥测）；OpenOSV 采用"按 schema 名匹配 + 全 schema 回退"策略兼容 |

### 1.3 现有播放架构走查（与本需求相关的四层）

#### （1）解码层（Android）
- 正常播放走**源码锁定构建的 libmpv + FFmpeg**（third_party/mpv/source-plan.json，mpv 0b7ed670 / FFmpeg 094a2f8a，8 个 .so 经 Linux 工作流构建，receipt 为 source-build.json），FFmpeg 走 MediaCodec 硬解（定制 patch 0007–0016）。
- 桥接：native/mpv/mpv_source.cpp（JNI ↔ libmpv，details JSON 在 mpv_source.cpp:904-936）→ MpvVideoBridge.kt → mpv_video_display.gd。
- **新增容器格式的既有先例**：native/mpv/mvc/ 下的自定义解复用器/解码器（ffmpeg_ts_mvc.c、ffmpeg_h264_mvc.c、edge264mvc_all.c 等），经 tools/environment/mpv-linux/mvc_patch.py 注入锁定 FFmpeg 源码树（demuxer 注册 :58-62、decoder 注册 :37-57），rebuild 后由 export_candidate.py 重新导出 receipt。

#### （2）投影识别层（Godot）
- 三层叠加：**文件名标记 → 容器/解码器元数据（mpv stereo-in）→ 帧形状启发式兜底**。
- app/godot/scripts/media_naming.gd：from_name()（:40）、complete()（:124）；**complete() 的 2:1 形状启发式（:149-150）会把"宽:高 = 2:1 且无标记"的画面默认判为 VR180 SBS**——OSV 打包帧恰好 6000×3000（2:1），**必须对 OSV 提前短路，否则会被误判**。
- 裁决落地：mpv_video_display.gd open_local()（:1088）→ _complete_layout()（:3647）→ _resolve_layout()（:3724）；空间视频（MV-HEVC）直通先例 :3673；FS3D 探测先例 :3380（native 侧线程探测 mpv_source.cpp:628-651）。
- 手动切换 UI：player_menu.gd 投影四宫格（:3002-3007）→ _activate()（:4104-4120）→ main.gd:8161-8175（projection_0..3 / stereo_* / fov_* / lock_mode）。

#### （3）渲染层（Godot）
- 几何枚举 app/godot/scripts/video_geometry.gd:3：{ FLAT, HALF_EQUIRECT, FISHEYE, EQUIRECT_360 }；球/半球 mesh 由 hemisphere()（:6）生成，**360 与 VR180 只差整球/半球 mesh**。
- 核心 UV 映射 include app/godot/shaders/video_coordinates.gdshaderinc：eye_uv()（:72-90，等距柱状/半球/等距鱼眼三种视线→UV 映射）、color_uv()（:92-104，SBS/TB 打包折回）。
- 主着色器 video_rvm_pair.gdshader（multiview 双眼），uniform 声明在 video_coordinates.gdshaderinc:1-24；mesh 应用 media_surface.gd:100 _apply_geometry()（EQUIRECT_360 :118-123 整球、VR180/FISHEYE≤180° :124-128 半球）。
- **关键结论：新增"双镜头鱼眼"只需在 shader 层加一种新的视线→采样映射，360/VR180 两种模式复用现有整球/半球 mesh 即可，模式切换零解码代价。**

#### （4）文件类型识别层
- Android（Kotlin）：DlnaClient.kt:554-555 VIDEO_EXTENSIONS（DLNA/SMB/归档/字幕导出共用）、MediaKinds.kt supportedFileName()（扫描总入口，未知扩展默认 fallthrough 为 video）、LocalVideoPicker.kt:26-29（SAF MIME 白名单）、AndroidManifest.xml:38-52（VIEW/SEND 意图）。
- Godot：environments/cinema_desktop_files.gd:4（桌面视频扩展名）、account_panel.gd:9（隐私目录清单）、subtitle_picker_filter.gd:29（字幕配对）。
- 缩略图/媒体信息：native/mpv/video_thumbnail_core.h:7-20（有限字节预算 demux + 解一帧 → 宽高/fps/HDR），Kotlin 侧 ThumbnailVideoReader.kt；播放态 details JSON 即媒体信息页数据源（media_info_page.gd:242）。

---

## 2. 改造目标与验收标准（DoD）

1. **直接播放**：Quest 3 上点击 .osv（本机 / SMB / U 盘）即进入播放，默认 **360° 全景 mono 模式**，声音正常，seek / 快进快退 / 外部字幕（同目录 XML/SRT）均可用，不黑屏、不卡死。
2. **360 ↔ VR180 可切换**：模式菜单"180° / 360°"对 OSV 即时生效（纯 shader/mesh 切换，**不重开解码会话**）；VR180 为前方半球 mono（**不强制立体**）；选择按 URI 记忆（复用 file_mode_memory.gd）。
3. **拼接质量**：有校准文件的片段按出厂 native_refine 参数拼接，重叠区默认羽化、无可见重影/错位（静态场景主观验收）；无校准文件时用内置默认参数（等距投影、单镜头约 190°）兜底拼接。
4. **性能**：6K/50fps 片段在 Quest 3 上不掉帧、视角拖动跟手；8K 片段行为明确（见 5.1 降级策略），不允许无声卡死。
5. **媒体库体验**：.osv 出现在媒体库（含 DLNA/SMB），有缩略图；媒体信息页显示"OSV · 双镜头 360 · 6K/50 · D-Log M/HLG/Normal"。
6. **色彩正确性**：HLG / Normal 片段色彩正常；D-Log M 第一阶段允许偏灰直出（在信息页标注），第二阶段 LUT 校正后达到与 DJI 导出一致的观感。
7. **兼容性安全**：现有所有格式（含 MV-HEVC 空间视频、FS3D、MVC）行为零回归；tools/Test-MkvMvcHost.py 等既有测试全绿。
8. **PCVR / Avata 360**：列入第二阶段，不影响第一阶段验收。

---
## 3. 总体方案设计

### 3.1 方案选型对比

| 方案 | 说明 | 判定 |
| --- | --- | --- |
| **A. 自定义 FFmpeg 解复用器 + 打包解码器（推荐）** | 新增 demuxer 内部嵌 mov demuxer，把两条 HEVC 轨按 PTS 交错成一条逻辑流；配套 decoder 内部开两个 HEVC 子解码器（MediaCodec 硬解），收齐双镜头帧后 **SBS 打包成单帧** 交给 mpv。mpv 看到的是一条普通视频流，**seek/音轨/字幕/缩略图/媒体信息全部走现有管线** | **采用**。完全贴合 native/mpv/mvc/ 既有先例与 mvc_patch.py 注入机制，对 mpv 上层零侵入 |
| B. mpv lavfi-complex 双输入 + 自定义双输入滤镜 | 不重编 FFmpeg 解码层，用 lavfi-complex 引用主文件 + movie= 第二路 | 否决。双路 hwdec 帧经 lavfi 需 hw upload/download，与本 fork 的 mediacodec Surface 直通路径冲突风险大 |
| C. 两个 mpv 实例分别解码两镜头 | 各自独立解码，Godot 收两路帧 | 否决。资源翻倍、seek/时钟同步不可控 |
| D. 工具箱离线转码（FFmpeg v360 滤镜拼接 → 标准等距 mp4） | 不实时播放，作为"OSV 导出"附加功能 | **不作为主路径**，列入 P2 可选功能（对 8K 超规格机器是兜底出路） |
| E. 先支持 .LRF 代理 | .LRF 是标准 H.264 SBS 2048×1024，现有管线直接可解 | **作为 P1 内部里程碑**：拼接 shader 的全部工作可先用 .LRF/合成 SBS 样本开发与验证，降低 native 工作风险；是否对用户开放 .lrf 入口另行决定 |

**选定架构：方案 A（主路径）+ 方案 E（P1 内部里程碑）。**

### 3.2 总体数据流

```text
.osv 文件
   │
   ▼
┌─────────────────────────────────────────────────────────┐
│ FFmpeg（锁定源码 + mvc_patch.py 注入）                    │
│  thru3d_osv demuxer: 内嵌 mov ×2                         │
│    输出: 1 条逻辑视频流(HEVC 包按 PTS 交错, lens 标签)     │
│          + AAC 音频流透传 + 流 metadata(osv_calibration) │
│  thru3d_osv decoder: 两个 hevc 子解码器(MediaCodec 硬解)  │
│    输出: 打包帧 6000×3000 SBS(yuv420p/p010le)            │
└─────────────────────────────────────────────────────────┘
   │ mpv 常规管线（seek/音轨/字幕/时钟不变）
   ▼
mpv_source.cpp:904 ── details JSON 附带 osv_calibration/osv_color_mode
   ▼
Godot: media_naming.gd 判 .osv → geometry=EQUIRECT_360, mono, osv 标志
mpv_video_display.gd → 校准 uniforms → video_rvm_pair.gdshader
   │
   ▼
video_coordinates.gdshaderinc 新增 osv 视线→双镜头 UV 映射 + 重叠羽化
   │
   ▼
media_surface.gd: EQUIRECT_360(整球) = 360 模式 │ HALF_EQUIRECT(半球) = VR180 模式
```

### 3.3 Native 层：OSV 解复用器 + 打包解码器

新文件（仿 native/mpv/mvc/edge264mvc_all.c 的单文件聚合风格，或拆 demux/dec 两个文件）：

**（1）demuxer ffmpeg_osv.c**（AVInputFormat "thru3d_osv"）
- read_probe：扩展名 .osv + ftyp 为 isom/iso2/mp41 且 moov 含两条 hvc1 轨（避免误吞普通 mp4）。
- read_header：对同一 URL 内部 avformat_open_input 两次（mov demuxer，喂自定义 AVIO 以支持 mpv 的 stream 回调），实例 A 选视频轨 0、实例 B 选视频轨 1；复用实例 A 的音轨包直接转发（AAC 透传）。
- 输出流：codec_id = AV_CODEC_ID_THRU3D_OSV 的单条视频流（宽 = 单镜头宽×2、高不变），codecpar->extradata 放镜头 0 的 hvcC；**镜头归属**用 packet side data（私有 tag）标记，避免改动 packet 结构。
- read_packet：按 PTS 归并两路视频包交错输出；音频包原样透传。
- read_seek：双实例同步 seek 到最近前置 IDR（GOP 60、无 B 帧，按 DTS seek 后从 IDR 起解码丢弃即可）。
- 时间戳：直接复用 mov 时间表（两轨共享 stts）；**处理 60 ms gap 后 trak2 IDR 错位一帧的 corner case**：以 djmd 序号/双路 PTS 对齐，错位时丢弃超前一路的首帧，后续自愈。
- 元数据透传：解析首帧 djmd 样本（必要时读 camd 嵌套 MP4），抽出 native_refine 槽两镜头的 DewarpParams + color_mode + digital_focal_length，JSON 化后写入**流级 AVDictionary**（mpv 会暴露为 metadata property）。
- **djmd protobuf 解析器**：格式无官方规范，按 OpenOSV 的 wire-format 容错解析实现（字段可选、未知跳过、packed/unpacked 兼容、schema 名匹配 + 全 schema 回退）。实现时对照 dvtm_osmo360.proto 与 Avata 360 编号差异表。许可证注意：OpenOSV 为 Apache-2.0，移植需保留版权头与 NOTICE 归属说明。

**（2）decoder thru3d_osv**（AVCodec）
- 内部 avcodec_open2 两个 HEVC 子解码器，走本 fork 的 MediaCodec 硬解路径（参考 patch 0007–0016 的解码器选择逻辑；10-bit Main10 输出 p010le，子解码器输出格式不支持时降级 8-bit yuv420p）。
- receive_frame：按 side data 镜头标签分别送包/收帧；**收齐同 PTS 两帧后打包**为 SBS 单帧（单镜头宽 W → 输出 2W×H；直接 av_frame_get_buffer + 逐面 memcpy，后续可用 NEON 优化）。
- 子解码器若输出 hw frame（opaque），先 av_hwframe_transfer_data 读回再打包；读回成本计入性能预算（见 5.2）。
- EOF/flush、错误恢复：一路解码失败时以另一路重复填充（保证不卡帧，画面退化可接受并记录日志）。

**（3）构建注入**
- tools/environment/mpv-linux/mvc_patch.py 增加注册：demuxer → libavformat/allformats.c（:58-62 同款）+ Makefile（:63-65）；decoder → libavcodec/allcodecs.c（:37-39）、codec_id.h（:41-44）、codec_desc.c（:45-52）、Makefile（:53-57）。新文件置于 native/mpv/mvc/。
- 重跑 tools/environment/mpv-linux/build_source.sh → export_candidate.py 重新导出 third_party/mpv/source-build.json receipt → Prepare-MpvAndroid.ps1 安装校验（docs/BUILD.md:53-65）。

**（4）mpv 桥小改**
- native/mpv/mpv_source.cpp:904-936 details JSON 构建处：把流 metadata 中 osv_* 键（校准 JSON、色彩模式、镜头数）抄入 media_details，供 Godot 侧读取。
- native/mpv/CMakeLists.txt:15：若新增 app 侧探测/工具源文件，加入 quest_mpv 源列表。

### 3.4 Godot 渲染层：双镜头鱼眼 shader 与 360/VR180 模式

**（1）shader 扩展（video_coordinates.gdshaderinc）**
- 新增 uniform 组：osv_enabled（bool）、每镜头一组 osv_lens0/1_intrinsic（fx, fy, cx, cy）、osv_lens0/1_distortion（k1..k5 或压缩参数）、osv_lens0/1_rotation（外参四元数 vec4）、osv_overlap_feather、osv_blend_center。
- 新增 osv_eye_uv(direction)：
  1. 对两个镜头分别计算：方向经外参旋转到镜头坐标系 → 与镜头主轴夹角小于 FOV/2 + margin 则为候选 → 按 DewarpParams 多项式鱼眼模型求逆得镜头像素 UV（具体正向模型与求逆公式在 P0 对照 OpenOSV docs/GEOMETRY.md 移植定稿；默认回退 = 等距投影 fov≈190°、光心居中）；
  2. 单候选：直接采样；双候选（重叠区）：按与各自主轴的角距 smoothstep 羽化混色；无候选：背景（实际镜头 >180°，正常不会出现）。
  3. 遮挡多边形（14 点）第一阶段可忽略（仅影响边缘小区域），列入 P2。
- 该函数对双眼（multiview eye_index）一致，OSV 为 mono，双眼同采样。

**（2）几何与模式（复用现有体系，零新枚举）**
- .osv 默认 Geometry.EQUIRECT_360（整球 mesh，media_surface.gd:118-123）= **360 模式**。
- 用户切"180°"→ Geometry.HALF_EQUIRECT（半球 mesh，:124-128）= **VR180 模式**，shader 映射不变，仅视角截断为前方半球；"按当前头姿居中"（沉浸视频已有功能）在 VR180 下天然可用。
- **关键改动点**：mpv_video_display.gd:3414 set_projection() 目前"切 VR180 强制立体"——需为 mono OSV 豁免；OSV 下投影切换**不触发 _request_revision()**（纯几何切换，重开解码会话白白打断播放），这是与现有路径最大的行为差异。

**（3）模式菜单（player_menu.gd）**
- OSV 播放时：投影四宫格保留 **180° / 360°**（Flat 可隐藏或保留为调试入口）；**立体布局 5 项禁用**（mono 源，_draw_mode() :3014 起）；鱼眼 FOV 滑条隐藏（FOV 来自校准文件，:3040）；信息页增加"OSV · 双镜头 · D-Log M"一行。

### 3.5 投影识别与自动布局

- media_naming.gd：from_name() 识别 .osv 扩展名 → 返回 {geometry: EQUIRECT_360, stereo: mono, osv: true}；**complete()（:124）对 osv 提前返回**——否则 6000×3000 打包帧命中 :149-150 的 2:1 → VR180 SBS 形状启发式，造成误判。
- mpv_video_display.gd：open_local()（:1088）布局优先级链不变（按文件记忆 > mode lock > 上次复用 > 自动），自动分支增加 OSV 规则；首帧后 _complete_layout()（:3647）合并 native 上报的校准元数据（走 media.details，格式对齐 spatial_video_metadata.gd 的既有做法）。
- 用户手动切换仍走 _remember_mode()（:3872）记忆，360/VR180 选择按 URI 持久化。

### 3.6 文件类型注册清单（.osv）

| 位置 | 改动 |
| --- | --- |
| android/.../DlnaClient.kt:555 VIDEO_EXTENSIONS | + "osv"（DLNA/SMB/归档/字幕导出自动生效） |
| android/.../MediaKinds.kt | 确认 fallthrough 行为，建议显式声明 osv → video |
| android/.../EmbyClient.kt:722 fileVideoExtensions | + "osv" |
| android/.../LocalVideoPicker.kt:26-29 | SAF MIME 白名单确认（application/octet-stream 已在列；补扩展名兜底） |
| android/.../AndroidManifest.xml:38-52 | VIEW/SEND 意图增加 .osv pathPattern（可选） |
| app/godot/scripts/environments/cinema_desktop_files.gd:4 | + "osv" |
| app/godot/scripts/account_panel.gd:9 PRIVATE_VIDEO | + "osv" |
| app/pcvr/godot/files.gd:36-37、platform_services.gd:17 | P2（PCVR 阶段） |

### 3.7 缩略图与媒体信息

- 缩略图：video_thumbnail_core.h 经新 demuxer 解出 SBS 打包帧即可用（双圆鱼眼缩略图可接受，P2 可裁单镜头）；LocalThumbnailPrefetch.kt 无需改动。
- 媒体信息：mpv_source.cpp 上报的 osv_* metadata 经 media_info_page.gd:242 video_page() 渲染为"OSV · 双镜头 360 · D-Log M/HLG/Normal · N K/fps"。
- 内嵌封面：OSV 的 covr/snal/tnal JPEG 在 moov/udta 中（索引表可查），embedded_cover_core.h 目前只认 attachment 流，P2 可按索引表提取作海报。

### 3.8 色彩（D-Log M）

- **第一阶段**：直出（画面偏灰），信息页标注色彩模式；同时把 mpv/FFmpeg 侧误判风险压住——OSV 的 colr 恒为 BT.709，D-Log M 片段必须按"SDR BT.709 容器 + log 编码"处理，不做 HDR 自动推断。
- **第二阶段**：shader 内嵌 DJI D-Log M → Rec.709 3D LUT（17³，约 49 KB，走 uniform 数组或纹理；曲线参照 OpenOSV docs/COLOR.md 的拟合方法或 DJI 官方 LUT），信息页增加"色彩校正 开/关"。HLG（color_mode=9）按 HLG→HDR 管线处理；Normal 直通。

### 3.9 陀螺仪增稳 / 地平线锁定（第三阶段）

- djmd IMU（1000 Hz 批量四元数）解析后按播放时间插值，shader 端对接缝映射做反向旋转（地平线锁定）或平滑（RockSteady 类）；VR 场景默认关闭、以"地平线锁定"开关呈现（VR 中视角由头动决定，强制增稳会打架）。
- Avata 360 需按 OpenOSV 的 productMount 方法处理机体安装方向（镜头轴为机体 +Y），且其 IMU 为 4 kHz、外参仅 Euler——共用解析器时按 1.2 节差异表分支。

---
## 4. 分阶段实施计划

### P0 格式调研与样片准备（先行，规模 S）
1. 获取真实样片：6K/50fps D-Log M、HLG、Normal 各一；8K 样片一；Avata 360 样片一（P2 用）。
2. ffprobe + OpenOSV osvtool probe 交叉验证容器结构、stts/stss、双轨同步关系，确认 1.2 节格式表。
3. 对照 OpenOSV docs/GEOMETRY.md 定稿 DewarpParams 正向模型与 shader 求逆公式；输出《OSV 格式与映射笔记》到 pd/docs/。
4. 制作合成样本：脚本生成"双 HEVC 轨 + AAC + djmd 样本"的 .osv（ffmpeg 拼接 + 手工构造最小 protobuf），供自动化测试；另备 .LRF 风格 SBS H.264 样本若干。
5. **产出物**：格式笔记、合成样本生成脚本、样片清单。

### P1 MVP：360 播放 + VR180 切换（规模 L，核心阶段）
1. **E1 拼接 shader（先行，可独立验证）**：video_coordinates.gdshaderinc + video_rvm_pair.gdshader 双镜头映射与羽化；用合成 SBS 样本 + .LRF 在现有 FISHEYE/SBS 路径下仿真验证接缝质量。（对应 3.1 方案 E）
2. **E2 native 适配器**：ffmpeg_osv.c demuxer + decoder + djmd 解析器；单测覆盖：probe、交错归并、seek 对齐、打包、元数据 JSON 化、Avata schema 回退。
3. **E3 构建链**：mvc_patch.py 注册 + rebuild + receipt 导出 + 真机安装校验。
4. **E4 mpv 桥与 details JSON**：mpv_source.cpp metadata 透传。
5. **E5 Godot 集成**：扩展名注册（3.6 清单）、media_naming.gd OSV 规则与 2:1 短路、mpv_video_display.gd 布局/校准 uniforms/set_projection 豁免、player_menu.gd 菜单调整、信息页。
6. **E6 验收**：第 2 节 DoD 第 1–5 条真机验收（Quest 3 为主，PICO 4 抽验）。
- 里程碑：.osv 点击即播 360，菜单切 VR180，6K50 流畅。

### P2 体验完善（规模 M）
1. D-Log M LUT 校正（3.8）；色彩模式自动识别。
2. 8K 降级策略落地（5.1）；.LRF 代理支持（导入/浏览加速、8K 兜底播放）评估。
3. PCVR 支持：demuxer/decoder 移植到 FFmpegPlayer 的 FFmpeg 6.x 构建（third_party/desktop-video/build_native_patch.py + app/pcvr/native/overlay.py + tools/pcvr/decoder.py EXTENSIONS 指纹），或 P2 内先走软件解码兜底。
4. Avata 360 真机样片验证（Euler 外参、4 kHz IMU、机体朝向）。
5. 遮挡多边形应用；内嵌封面提取；工具箱"OSV 导出等距 mp4"（3.1 方案 D，FFmpeg v360）。
6. 性能优化：打包 memcpy NEON 化 / 零拷贝路径评估。

### P3 高级能力（规模 M，按反馈排期）
1. IMU 地平线锁定 / RockSteady 类增稳（3.9）。
2. 光流接缝（OpenOSV 级拼接质量）——计算量大，仅评估可行性，默认不做。
3. 多机型号 schema 自动适配回归保障。

---

## 5. 风险与对策

| # | 风险 | 影响 | 对策 |
| --- | --- | --- | --- |
| 5.1 | **双路 HEVC 硬解规格**：Quest 3 单路 8K60 Main10 可行，但双路 8K50（打包 7680×3840@50）大概率超规格；双路 6K50 需实测 | 8K 片段无法流畅 | 性能探针先行（P0）；8K 降级：优先引导 .LRF/导出，或子解码器输出半分辨率；DoD 2.4 允许 8K 明确降级提示 |
| 5.2 | MediaCodec 10-bit 输出格式：子解码器可能输出 opaque Surface 帧，打包需读回 | CPU 读回 20–50 MB/帧，开销 1–3 ms/帧 | 预算内接受（50 fps 帧预算 20 ms）；P2 评估 GPU 双纹理直通（render-bridge 扩展） |
| 5.3 | **djmd 格式无官方规范**，字段编号随 schema/固件变化 | 解析错→拼接错 | 全盘移植 OpenOSV 的 wire-format 容错解析 + schema 回退策略；无校准时默认参数兜底，播放不阻断 |
| 5.4 | 打包帧 2:1 触发 media_naming.gd:149-150 VR180 SBS 误判 | 自动布局错 | P1-E5 对 osv 提前短路（3.5），并加单测 |
| 5.5 | VFR/掉帧与 60 ms gap 后 IDR 错位 | seek 后短暂不同步/花帧 | demuxer 层按 djmd 序号对齐 + 超前帧丢弃自愈（3.3）；夜间高 ISO 长片段纳入样片测试 |
| 5.6 | mpv 对自定义 codec/demuxer 的兼容（hwdec 自动探测、格式上报、缩略图路径） | 播放/缩略图失败 | 保持 decoder 输出标准 yuv420p/p010le sw 帧，mpv 视为普通软解流；用 video_thumbnail_core.h host 测试先行验证 |
| 5.7 | 锁定的 FFmpeg/mpv 源码升级时注入冲突 | 构建失败 | 走 mvc_patch.py manifest 与 Prepare-MpvAndroid.ps1 hash 校验链，冲突在构建期暴露而非运行期 |
| 5.8 | D-Log M 被当成普通 BT.709 显示 | 画面发灰（功能可用） | 第一阶段信息页标注 + 文档说明；第二阶段 LUT（3.8） |
| 5.9 | Avata 360 安装方向（机体/镜头坐标系） | P2 拼接方向错 | 严格按 OpenOSV productMount 方法移植，P2 真机样片验收 |
| 5.10 | 打包 memcpy 与 mpv 软解上传链路的额外拷贝 | 发热/掉帧 | P1 实测；必要时 P2 上移 GPU 零拷贝（5.2 对策） |

---

## 6. 测试计划

1. **Host 测试**（Linux，不依赖真机）：仿 tools/Test-MkvMvcHost.py 新增 tools/Test-OsvHost.py——合成 .osv 走 demuxer/decoder/缩略图核心，断言：probe 命中、包交错顺序、seek 后首帧 PTS、打包尺寸/格式、校准 JSON 字段、Avata schema 回退。
2. **单元测试**（tests/native/，参考 tests/native/video_output_policy_test.cpp）：djmd protobuf 解析（正常/packed/缺字段/未知 schema）、2:1 启发式短路（Godot 侧测试跟随现有框架）。
3. **真机验收**：第 2 节 DoD；另测：长时间播放（30 min+）发热与掉帧、掉帧片段（夜间高 ISO）seek、SMB/DLNA 来源播放、后台字幕翻译等既有功能对 .osv 的兼容。
4. **回归**：tools/media/Test-MediaCompatibilityHost.py、MVC/FS3D/DV 相关测试全绿；CHANGELOG 记录。

---

## 7. 参考资料

- OpenOSV（Apache-2.0）：docs/FORMAT.md（容器/djmd/索引表/VFR）、docs/GEOMETRY.md（镜头模型与映射）、docs/COLOR.md（D-Log M 转换）、proto/dvtm_osmo360.proto（schema 转录）
- 本仓库：docs/ARCHITECTURE.md、docs/SOURCE_GUIDE.md、docs/BUILD.md:53-65（libmpv/FFmpeg 构建链）
- 本仓库先例：native/mpv/mvc/（MVC 自定义 demuxer/decoder）、native/mpv/spatial/quest_spatial_video.h（私有元数据探测上报）、native/mpv/fs3d_probe.h（侧线程格式探测）
