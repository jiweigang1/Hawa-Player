# 大疆 `.osv` 原片播放原理解析

> 分析对象：本仓库当前版本（上游 Thru3D Media Player **0.20.12** 合入后的官方实现，合并提交 `62bdb17d`）。  
> 相关说明：仓库旧计划文档 `pd/大疆OSV格式支持开发方案.md`（v0.20.7 参考 OpenOSV 编写，当时仓库无 OSV 代码）在工作区已被删除（git HEAD 仍有记录）。本文分析的是 0.20.12 实际运行的代码：**第 1~13 章**为原装背靠背拍 360° 的原理解析，**第 14 章**为改装“双镜头前置拍 VR180”直接播放的完整开发方案。

---

## 1. 一句话原理

大疆 `.osv` **不是普通的单目视频**，而是一个包含 **两条独立正方形鱼眼视频轨（前后两颗约 200° 广角镜头）+ 一条 `djmd` 私有数据轨（protobuf 编码的镜头标定与逐帧陀螺仪姿态）+ 内嵌封面** 的 MP4 容器。

本播放器的做法是**实时 GPU 拼接（on-the-fly stitching）**，不做离线转码，也绝不只拿一颗镜头画面硬放：

1. **MPV 负责第一路画面 + 音频 + 主时钟**：MPV 照常解封装、硬解第一条视频轨并播放音轨，用它的播放时钟（`pts`）驱动全片进度。
2. **自研 `SecondLens` 管线负责第二路画面 + 实时陀螺仪数据**：原生层另起一个独立的 FFmpeg `AVFormatContext` 读同一个文件，只挑第二条视频轨和 `djmd` 轨的数据包；视频包送进 Android NDK `AMediaCodec` 硬件解码器输出到 `AImageReader`，`djmd` 包则实时解析出陀螺仪姿态写入姿态缓存 `LiveAttitude`。
3. **按时间戳 `pts` 配对两路画面**：MPV 要画 `pts` 时刻时，`SecondLens::match(pts)` 在 `±1.5 ms` 容差内找出同一时刻的第二路已解码帧（找不到时有跳关键帧重同步、超时等待和 1 秒内旧帧补位机制）。
4. **GPU 单趟拼接成 2:1 等距柱状全景图**：两路解码帧的 `AHardwareBuffer` 通过 `EGLImage` 零拷贝变成 `GL_TEXTURE_EXTERNAL_OES` 纹理；拼接器（`Stitcher`）在 GPU 上做**反向光线投射**：全景像素方向 → 陀螺仪防抖旋转（可开关）→ 分别代入两颗镜头各自的多项式鱼眼畸变模型 → 结合实时计算的**动态接缝视差表与曝光/雾度补偿表**决定取自哪颗镜头（或在接缝窄带内融合）→ 输出一张完整的 `panorama_width × panorama_width/2` 360° 全景图。
5. **作为普通 2D 360° 全景视频上屏**：输出要么在 `LayerCopy` 线程直接画进 OpenXR 合成层（最高 `7680×3840`，绕过眼缓冲二次采样），要么作为 `SurfaceTexture` 交给 Godot 以 `geometry = EQUIRECT_360`、`stereo = false`（2D 单目 360° 全景）贴到全景球面上，由头显位姿控制视线方向。

**关键红线**：只要文件被识别为 `.osv`（DJI），一旦标定解析失败、轨道布局不符、或设备无法提供第二路硬解码器，播放**直接报错终止**，绝不退化成“把一颗镜头的正方形原片当普通视频放出来”。

---

## 2. 代码地图

| 模块 | 文件 | 职责 |
| --- | --- | --- |
| DJI 专属格式解析 | `native/mpv/insv/osv_format.h` | 手写 protobuf wire 解析；从 `djmd` 首帧提取双镜头标定，从后续 `djmd` 帧提取逐帧四元数姿态；`LiveAttitude` 姿态缓存与插值 |
| 通用模型与稳像数学 | `native/mpv/insv/insv_format.h` | `Recording` / `Lens` / `Matrix` 数据结构、四元数与矩阵运算、`steady_view` 视线稳定 |
| 镜头投影模型 | `native/mpv/insv/insv_lens.h` | `lens_numbers` 标定归一化、`lens_project` CPU 参考投影（与 shader 严格一致）、`steady_view` 四元数插值 |
| 拼接总控与 JNI | `native/mpv/insv/insv_film.cpp`、`insv_film.h` | `open_film` 轨道检查/标定加载/双解码器创建、`Film` 接口与全局 handle 表、`SeamWorker` 后台接缝线程、帧配对调度 |
| 第二路读取与硬解 | `native/mpv/insv/insv_stream.h` | `Input` 独立容器读取、`djmd` 包旁路回调、关键帧索引、`AMediaCodec` 解码线程、按 `pts` 配对与超时自愈 |
| 输入源与网络重连 | `native/mpv/insv/insv_input.h` | 自定义 256 KB AVIO：本地 `pread64` 无共享偏移读取；HTTP 断线 Range 续传、跳读重连、取消中断回调 |
| 网络预读协同 | `native/mpv/insv/read_reach.h` | `ReadAhead` / `Reach`：预读时长/内存窗口、与 MPV 主读取器的跟随距离 `leash` 约束 |
| GPU 拼接渲染 | `native/mpv/insv/insv_gpu.h` | `Stitcher`：GLSL ES 3.00 投影/混合着色器、0.75° 顶点网格 6 条带实例化绘制、`EGLImage` 零拷贝纹理、接缝条带 PBO 异步回读 |
| 动态接缝算法 | `native/mpv/insv/insv_seam.h` | `SeamFinder`：条带相关性匹配、环形动态规划找接缝、视差曲线平滑、对数亮度比估计曝光与雾度差 |
| 内嵌封面 | `native/mpv/insv/insv_cover.h` | `osv_file()` 判断 `djmd` 轨；从 MP4 `covr` box 或 JPEG APP 段抽内嵌封面（不解码视频） |
| MPV 侧挂钩 | `native/mpv/mpv_source.cpp` | 识别 `insv` 片源、调整 MPV readahead/cache 参数、seek 前发 `hint`、网络饥饿时全局暂停、渲染帧配对与全景输出宽高改写 |
| Android 预检 | `android/player-plugin/src/main/java/org/vrpassthroughplayer/plugin/InsvPreflight.kt` | 文件名/候选判定（`insv`/`lrv`/`osv`/改名识别）、`djmd` 轻量预检、错误映射、全景输出宽度上限计算 |
| Android 播放编排 | `android/player-plugin/src/main/java/org/vrpassthroughplayer/plugin/MpvVideoBridge.kt` | `openInsv` 主文件/预览文件回退、`dual` 开关、`InsvNative.open` 调用、layer 与 Surface 尺寸/生命周期绑定、稳像开关透传 |
| 合成层直接绘制 | `android/player-plugin/src/main/java/org/vrpassthroughplayer/plugin/LayerCopy.kt` | `drawInsv` 在拷贝线程内把 MPV 第一路帧与第二路拼成全景，直接 swap 到 OpenXR `VideoLayer` |
| Godot 层识别与设置 | `app/godot/scripts/media_naming.gd`、`mpv_video_display.gd`、`media_facts.gd`、`player_menu.gd`、`playback_errors.gd` | 识别 `osv` 并强制 `EQUIRECT_360` + `stereo=false`、禁用不兼容的 Alpha 图层路径、显示拼接后分辨率、稳像设置项与错误文案 |

---

## 3. `.osv` 容器与轨道布局

### 3.1 轨道结构

用 FFmpeg `avformat_open_input` 打开 `.osv` 后，`insv_film.cpp` 中的 `video_tracks()` 枚举所有视频流，但**跳过封面缩略图流**（`AV_DISPOSITION_ATTACHED_PIC`）：

- **视频轨数量**：必须为 1 或 2（`insv_film.cpp:233-234`）。
  - DJI `.osv` 原片正常是 **2 条视频轨**（前镜头、后镜头），两轨分辨率相同且**必须是正方形**（`a->width == a->height && b != nullptr && b->width == a->width && b->height == a->height`）。
  - 若只有 **1 条视频轨且是正方形**（`pair = !b && square`，`insv_film.cpp:242`），说明是“一颗镜头单独一个文件”的导出形态：需要调用方传入另一颗镜头的配套文件 `ask.other`（`insv_film.cpp:272-279` 会额外打开 `ask.other` 校验尺寸一致）。若找不到配套文件，直接拒绝（`reason = one_lens`）。
  - 若只有 1 条视频轨且宽 = 2×高（2:1），那是已经导出好的平面 360° 全景（例如 DJI Mimo 导出的全景 MP4 被改了扩展名），仅在文件名具备相机特征（`named = true`）时才当全景处理。
- **编码格式**：H.264（AVC）或 HEVC（H.265）。硬解 MIME 在 `SecondLens` 里按 `codec_id` 选 `video/avc` 或默认 `video/hevc`。
- **10-bit 判定**（`insv_film.cpp:252`）：当 `codec_id == HEVC` 且 `extradata_size >= 23` 时，检查 `hvcC` 的 `bitDepthLumaMinus8`（`extradata[17] & 7 == 2`），结果以 `ten_bit` 传给上层，用于 `LayerCopy` 的 `deep`（深位宽色彩空间标记）避免 10-bit 素材灰阶损失。

### 3.2 `djmd` 数据轨——区别于 Insta360 `.insv` 的核心标志

DJI 不用 Insta360 那种放在 MP4 文件末尾的 `insv` trailer 存标定，而是把标定和逐帧传感器数据作为一条**独立的 MP4 数据轨**写进文件：

- 轨道识别条件（`notes_track`，`insv_film.cpp:217-221`）：  
  `stream->codecpar->codec_tag == MKTAG('d', 'j', 'm', 'd')` 且 `avformat_index_get_entry(stream, 0)` 存在（即它在 MP4 `stbl` 索引里有 sample 条目，可直接按偏移随机读取）。
- `osv_file()`（`insv_cover.h:21`）也正是用“存在带索引的 `djmd` 轨”来认定一个 MP4 是 DJI `.osv`。
- `djmd` 轨的**每一个 sample 就是一条完整的 protobuf 二进制消息**：
  - **第 1 条 sample**：包含相机型号、固件、schema 版本以及前后两颗镜头的完整标定参数（也会带一份姿态）。
  - **后续每条 sample**：按视频帧时间对应，记录该时刻前后的 IMU/陀螺仪采样（`insv_film.cpp` 注释：`DJI's track of notes`）。
- **读取方式**：打开阶段只需要第一条标定消息。代码通过 `avformat_index_get_entry(format->streams[notes], 0)` 拿到首条 sample 在文件里的字节偏移 `entry->pos` 和长度 `entry->size`（上限钳制 1 MiB），用 `Input` 的 `reader()(pos, buf, size)` 精确读这一段字节即可（`insv_film.cpp:260-263`），**不需要顺序扫描整个文件**。因此 `osv` 标定解析非常快（通常几毫秒），且解析前会记住 `avio_tell(format->pb)` 并在解析后 `avio_seek` 回原位置，避免破坏 FFmpeg MP4 demuxer 的内部读指针状态（`insv_film.cpp:255, 268-269` 注释专门解释了为什么不能 seek 到 0：MP4 reader 把 seek 到 0 当成新文件会丢弃索引）。

### 3.3 文件名识别（含改后缀/改名）

`InsvPreflight`（`InsvPreflight.kt:14-23`）在真正打开 demuxer 前先判断“像不像”：

- `candidate(path)`：扩展名为 `.insv`、`.lrv` 或 `.osv`（忽略查询串 `?`、锚点 `#` 与大小写）。
- `dji(name)`：去掉查询串后扩展名为 `.osv`（大小写不敏感）。
- `renamed(name)`：扩展名被改成 `.mp4` / `.mov`，但文件名严格匹配正则：
  `(?i)^(VID_\d{8}_\d{6}_\d\d_\d+|CAM_\d{14}_\d{4}_D(_\d+)?)\.(mp4|mov)$`
  - `VID_20200101_120000_00_0001.mp4` 这类 `VID_` 前缀对应 Insta360 原片命名；
  - `CAM_20200101120000_0001_D.mp4` 这类 `CAM_..._D` 前缀对应大疆 Osmo 360 原片命名；
  - **特意不匹配 `DJI_` 前缀**（`InsvPreflightTest.kt:49` 断言 `renamed("DJI_20200101120000_0001_D.mp4") == false`）：因为 `DJI_` 是大疆 Osmo Action / Pocket 等**普通平面相机**的默认文件名前缀，把它们误判成 `.osv` 原片去开双路拼接会耽误正常平面视频播放。

这样即使从电脑拷贝时把 `CAM_..._D.OSV` 重命名成 `..._D.mp4` 方便预览，播放器依然能尝试按双镜头原片拼接（失败则按第 11 节规则回退）。

### 3.4 内嵌封面

`insv_cover.h` 不需要拼全景就能拿到封面：优先从 MP4 `udta/meta/ilst/covr/data` 抽取 `jpeg`/`png` 数据；若没有则从视频流开头的 JPEG APP 段（EXIF/厂商私有 APP marker）里找内嵌缩略图。缩略图列表与详情页海报因此不受视频拼接是否开启的影响。

---

## 4. 整体播放链路与线程模型

```mermaid
flowchart LR
    subgraph OSV[".osv (MP4 容器, 本地 fd 或 HTTP)"]
        V1["视频轨 1 (前镜头, 方形鱼眼)"]
        V2["视频轨 2 (后镜头, 方形鱼眼)"]
        DJ["djmd 数据轨 (protobuf 标定 + IMU 姿态)"]
        AU["音频轨 (AAC 等)"]
    end

    V1 --> MPV["MPV demuxer + hwdec<br/>(主时钟 pts / 音频 / seek / pause)"]
    AU --> MPV

    subgraph INS["native/mpv/insv 自研子系统"]
        subgraph MAIN["输入与标定 (open_film 一次性)"]
            CAL["首条 djmd sample -> parse_osv<br/>双镜头内参/畸变/相对朝向"]
        end
        subgraph SL["SecondLens (独立线程组)"]
            L["loader 线程: 独立 AVFormatContext<br/>av_read_frame 按 index 读流"]
            W["worker 线程: AMediaCodec 硬解<br/>start_codes 转 Annex-B + 补 SPS/PPS"]
            L -- "视频包入 packets 队列" --> W
            L -- "djmd 包 pts + payload" --> LA["LiveAttitude 实时姿态缓存"]
            W -- "AImage (AHardwareBuffer)" --> RQ["ready / held 帧队列 (容量 3+1)"]
        end
        SW["SeamWorker 后台线程<br/>SeamFinder 视差/亮度匹配"]
        ST["Stitcher (GLES3, 绘制线程)"]
    end

    DJ -- "首条 sample (按 index 偏移直读)" --> CAL
    DJ --> L
    V2 --> L
    RQ -- "match(pts) ±1.5ms" --> ST
    MPV -- "第一路解码 AHardwareBuffer + pts" --> ST
    LA -- "steady_view(pts) 四元数插值" --> ST
    ST -- "接缝条带(每 ~60ms 抽样)" --> SW
    SW -- "SeamTable (视差+曝光+雾度)" --> ST

    ST --> OUT1["LAYER 路径: LayerCopy.drawInsv<br/>直接画进 OpenXR VideoLayer (≤7680×3840)"]
    ST --> OUT2["眼缓冲/Surface 路径: mpv renderer<br/>画到 insv_width × insv_width/2 输出纹理"]
    OUT1 --> COMP["OpenXR 合成器: 360 Equirect Layer"]
    OUT2 --> GD["Godot: EQUIRECT_360, stereo=false<br/>全景球面网格"]
```

### 4.1 为什么第一路交给 MPV、第二路自己解？

`Film` 接口的 `draw()` 签名（`insv_film.h:19`）揭示了这个设计：

```cpp
// `first`: the picture MPV decoded (width x height visible) of time `pts_us`.
virtual bool draw(AHardwareBuffer* first, int64_t pts_us, ...) = 0;
```

- **时间基准只有一套最可靠**：视频播放（声画同步、暂停、倍速、seek、网络缓冲暂停）天然由 MPV 的主时钟和音频输出决定。让 MPV 正常播放第一条视频轨，第二路只需“追赶 MPV 的 `pts`”即可，避免了双播放器时钟互相对齐的经典难题。
- **零拷贝**：MPV 在 Android 上硬解输出本来就在 `AHardwareBuffer`（GPU 显存）里。通过 MPV 的 `MPV_RENDER_PARAM_QUEST_EXPORT` 扩展参数（`mpv_source.cpp:2469` 或 `LayerCopy` 队列），播放器直接把这块 `AHardwareBuffer` 交给 `Film::draw`，全程不下载到 CPU 内存。
- **代价是需要同时跑两颗硬解码器**：第二路 `AMediaCodec` 必须常驻解码一颗 6K 方画幅。这就是为什么有 `second_decoder` 硬件能力检查，以及 `InsvPreflight` 把 `second_decoder` 失败映射成专门的“设备无法同时解码两路”错误。

### 4.2 `InsvNative` JNI 生命周期

`insv_film.cpp:310-363` 暴露给 Kotlin `InsvNative` 的原生方法：

- `open(probe, path, other, ca, proxy, dual, named, start_ms, ahead_mib)` → 返回 JSON（成功含 `handle`、`panorama_width` 等；失败含 `handle:0`、`reason`、`detail`）。
- `draw(handle, hardware_buffer, timestamp_ns, width, height, out_width, out_height, flip)` → 在当前 GL context 绘制一帧全景。
- `releaseGl(handle)` → 在 GL context 销毁前释放 `EGLImage` / texture 句柄。
- `steady(handle, enabled)` → 开关陀螺仪防抖稳像。
- `stats(handle)` → 返回运行统计 JSON（已画帧数、单镜头帧缺失次数、第二路领先量 `second_ahead_ms`、等待最久毫秒数、稳像状态等，日志 tag 为 `QuestInsv`）。
- `cancel(handle)` / `close(handle)` → 打断所有阻塞读取并关闭第二路解码器。

---

## 5. 标定解析：`parse_osv` 怎样读出双镜头参数

文件：`native/mpv/insv/osv_format.h`。

### 5.1 纯手写 protobuf wire 解析器（不引第三方库）

为避免给 Android native 库引入完整 protobuf 依赖、也避免坏包导致 protobuf 库抛异常，作者写了一个极简的 wire-format 游标（`osv_format.h:24` `next`）：

- 解析 `key = (field_number << 3) | wire_type`；支持 varint（wire 0）、64-bit（wire 1，或按长度切分的 packed floats）、length-delimited（wire 2）、32-bit float（wire 5）。
- `inside(msg, size, path, depth, out, out_size)` 按给定的**字段编号路径数组**（如 `{2, 6}`）逐层钻进嵌套 message。
- `real(msg, size, field)` 读取某个字段的 float32（wire 5）；`whole(msg, size, field)` 读取 varint（wire 0）。
- `words(msg, size, field, out, count)` 读取一个固定个数 float32 的数组（连续 32-bit wire 或 packed wire 2 都兼容）并转成一个四元数（要求 `0.9 < 模长 < 1.1`，防止把非单位四元数或垃圾字节当成旋转）。

**隐私安全设计**（`osv_format.h:17-21` 注释、`:63-74` 检查、`insv_film.cpp:184-188`）：  
标定消息附近紧挨着机身序列号字符串，而某些固件版本会把序列号写进“非预期字段位置”。代码**故意不根据字符串内容猜字段**，且所有解析失败返回给 JNI 的 `detail` 都会经过 `refused()` 过滤，只保留字母、数字、空格和连字符（剔除一切可能夹带序列号/路径标点的内容），日志中绝不打印原始字符串。

### 5.2 标定所在字段路径与两代机型差异

| 项目 | Osmo 360（一代，`generation = 1`） | Osmo 360 II（二代，`generation = 2`） |
| --- | --- | --- |
| 标定块 protobuf 路径 | `{2, 6}` | `{2, 5}` |
| 标定块内查找镜头对的路径前缀 | `{2}`（块下第 2 个节点）下第 `from` 与 `from+1` 个槽位 | 同左 |
| `bent`（切向畸变）模式 | 关闭（仅用常规槽位对） | 当 `home`（`{2}` 下字段 11 位置对应的基准槽位索引，代码用 `slotAt` 找第一个存在的候选槽 `{17,3,1,11}`）为 `5`，且块内路径 `{11}` 的 varint `whole == 1` 时开启，**固定使用槽位 11 与 12** |
| 切向畸变参数来源 | 不读取（置 0） | 槽位 `osv_lens` 内**字段 20** 的两个 float32 → `bent[0]`、`bent[1]` |
| 逐帧姿态回退路径 | `{2, 9}` | `{2, 22}` |
| 机身坐标系安装矩阵 `body` | `[[0,1,0],[1,0,0],[0,0,-1]]` | `[[0,-1,0],[0,0,1],[-1,0,0]]` |

（对应代码：`osv_format.h:145-158` 槽位选择与 `bent` 判定、`osv_lens` 内字段 20 读取（`osv_format.h:101-117`）、`osv_attitude` 内姿态回退（`osv_format.h:119-136`）、`body` 矩阵（`osv_format.h:178`）。代码注释说明“11 是唯一切向项有效的槽位”。）

### 5.3 单个镜头的参数（`osv_lens`，`osv_format.h:101`）

在每个槽位下找到路径 `{10}` 的 `osv_lens` 子消息（若 `{10}` 不存在则试 `{9}`），解析以下字段：

| `osv_lens` 字段号 | 含义 | 校验条件 |
| --- | --- | --- |
| `1`, `2` | 焦距 `fx`, `fy`（单位：像素） | `side/8 < fx, fy < side/2` |
| `3`, `4` | 光心/主点 `cx`, `cy`（单位：像素） | 偏离图像几何中心 `side/2` 的幅度 `< side/8` |
| `5`, `6`, `7`, `8` | 径向畸变系数 `k1`, `k2`, `k3`, `k4` | 绝对值均 `< 10` |
| `15` | 第 5 阶径向畸变系数 `k5`（存入 `Lens.rest[0]`） | 绝对值 `< 10` |
| `20`（packed floats，仅 `bent` 模式） | 切向畸变系数（存入 `rest[1]`、`rest[2]`，即后续公式的 `bent[0]`、`bent[1]`） | 绝对值 `< 10` |
| `10`（及要求相等的 `11`） | 完整标定方图的边长 `side` | `字段10 == 字段11`，且 `256 <= side <= 32768` |
| `28` | 镜头坐标系相对标定坐标系的安装四元数（float32 顺序 **w, x, y, z**，转 3×3 旋转矩阵 `place`） | 四元数模长 ∈ `(0.9, 1.1)` |

- `angular = true`：标记该镜头使用**离轴角（角度）多项式鱼眼模型**（后面第 7 节详述）。
- `lens[0]`（前镜头）与 `lens[1]`（后镜头）的相对安装旋转矩阵直接由 `place` 计算：
  ```text
  between = place[1] · place[0]ᵀ
  ```
  随后做**背对背几何校验**：要求 `between.m[8] <= -0.9`（`osv_format.h:162` 检查 `m[8] > -0.9` 即拒绝）。`m[8]` 是 `place[1]` 的 Z 轴（镜头光轴朝向）与 `place[0]` 的 Z 轴的点积——`≤ -0.9` 意味着两颗镜头的光轴夹角至少约 `154°`（接近 180° 反向）。  
  这个检查能挡掉“相机参数没写全/两个槽位其实是同一颗镜头的重复标定”的坏文件，防止把同一颗镜头画面拼两遍。
- 校验通过后：
  - 第一镜头局部方向到相机基准系直接用 `lens[0].turn = Identity`（单位阵）；
  - 第二镜头局部方向到相机基准系用 `lens[1].turn = between`（其内置的半圈旋转已包含在 `turn` 矩阵里，见 `insv_gpu.h:15` 注释）。
  - `file.two_tracks = true`、`file.calibrated = side`。

### 5.4 抗裁切处理：标定边长 `calibrated` 与实际画幅边长 `shown`

这是一个非常细致的工程细节（`osv_format.h:172-177`）：

- 相机的标定是在一个固定边长的“标准画布”（`calibrated`）上做的。
- 某些拍摄规格（例如 6K 模式）相机会**裁掉画面四周一圈再编码**（例如每边少几十个像素），所以 MP4 轨道里的实际画面边长 `a->width` 小于标定画布边长。
- 如果直接拿原标定的 `fx, cx` 套到较小的画面上去投影，主点位置就会偏。
- 代码的处理：从标定消息的另一个子结构 `about`（路径 `{8}` 的子项 `{1}` 字段 `1`）读到一个实际焦距参考值 `focal`。若满足：
  ```text
  focal * 0.9 < fx < focal
  ```
  说明两者属于同一套物理焦距，于是按比例求出当前编码画幅对应的“有效画布边长”：
  ```text
  shown = round(width · fx / focal)
  ```
  且要求 `0.9 · calibrated < shown < calibrated`。若条件不满足（例如读取失败或比例异常），保守回退 `shown = calibrated`。
- 后续 `lens_numbers`（`insv_lens.h:48-53`）会计算被裁掉的单边宽度 `edge = (calibrated - shown) / 2`，把光心修正为 `cx' = (cx - edge) / shown`、焦距归一化为 `fx' = fx / shown`，与实际进入解码器的像素一一对应。

---

## 6. 陀螺仪姿态与防抖原理

### 6.1 从 `djmd` 帧消息提取当前姿态（`osv_attitude`，`osv_format.h:119`）

大疆在 `djmd` 帧数据里记录的是**以约 1000 Hz 频率采样的一批 IMU 数据**，一帧画面通常对应约 8~16 个 IMU 样本。播放器不是随便拿第一个或最后一个样本，而是有目的地做“曝光时刻对齐”：

1. 按 protobuf 路径 `{3}` 进入帧主体消息。
2. 在 `{3, 2, 1}` 列表下收集所有 field number 为 `3`、wire type 为 `2` 的子消息，跳过前 `motion.late` 个（默认 `motion.late = 7`），取**第 8 个**（`osv_format.h:125` 中 `count++ <= motion.late`）。  
   *代码注释解释：一帧的 IMU batch 中有多个采样条目，第 7/8 个对应曝光中点（shutter midpoint）的偏移——快门曝光有持续时间，取曝光区间中点的姿态才能和“这一帧画面实际拍到的视角”对齐，避免画面和地平线对不齐产生果冻/倾斜。*
3. 如果没有 `{3, 2, 1}` 这种列表结构（不同固件版本布局不同），回退到固定路径 `{2, generation == 1 ? 9 : 22}` 读取四元数。
4. 得到机身姿态四元数 `turn`（转矩阵）后，换算成播放器渲染管线约定的 `world → camera`（世界方向转相机方向）旋转：

   ```text
   Q = axesᵀ · mount · turnᵀ · world · axes
   ```

   其中（见 `osv_format.h` 的 `osv_attitude` 末尾矩阵组合）：
   - `turnᵀ`：IMU 四元数若表示 camera→world（或机体→世界），转置后变为世界→机体旋转；
   - `mount = place[0] · body`：把机体旋转映射到“前镜头标定安装坐标系”；
   - `axes` 与 `world`：两个固定换基矩阵，负责把 DJI 的右手/轴向习惯转换到播放器统一的“相机 x 右、y 下、z 前，世界 z 向上”坐标系。

   最后把 `Q` 转成四元数按 `(x, y, z, w)` 存储为 `Attitude { us, q }`，其中 `us` 为该 sample 相对影片起点的微秒时间戳。

### 6.2 双通道供给 `LiveAttitude`

1. **打开时**（`open_film`）：首条 `djmd` sample 解析成功后，立刻调用一次 `osv_attitude(..., us=0, &start)`，把起始时刻姿态放进 `Recording.attitude` 并标记 `attitude_from = "recorded"`。
   - 若这一步失败：`motion.generation = 0` → `LiveAttitude::follows()` 返回 `false`（`osv_format.h:194`）。此时 `OpenFilm` 仍然可以拼接画面，但**不做实时姿态稳像**（`live.view` 返回单位阵），并且**不会把 `notes`（`djmd`）轨交给 `SecondLens` 去订阅**（`insv_film.cpp:103-104`），节省 IO。
2. **播放中**（实时流式补充）：若 `follows()` 为真，`SecondLens` 的读取线程每从 MP4 里读到一个属于 `djmd` 轨的包，不解码成画面，而是直接回调：
   ```cpp
   [this](int64_t us, const uint8_t* data, size_t size) { live.add(&file, us, data, size); }
   ```
   （`insv_film.cpp:104` → `insv_stream.h:124`）内部调 `osv_attitude` 解析该 sample 的四元数，加锁按时间戳**有序插入** `LiveAttitude` 的双端队列（队列里已有同时间戳或更新数据时丢弃过期值；队列设容量上限防止无限增长）。

这样即使第二路视频解码偶尔落后于读取线程，陀螺仪姿态也总能**先于画面**到达 `LiveAttitude`，保证 MPV 在 `pts` 时刻画画面时能查到覆盖该 `pts` 的姿态样本。

### 6.3 `steady_view`：怎样用历史姿态算出“不晃”的视线旋转

文件：`native/mpv/insv/insv_lens.h:82`（`steady_view`）。

给定影片当前播放时刻 `pts_us`：

1. 在 `Recording.attitude`（有序样本数组）里找到包围 `pts_us` 的相邻两个样本 `[t0, t1]`，线性插值后归一化四元数：
   - 若相邻两个样本间隔 `t1 - t0 > 500 ms`，说明中间一段时间的姿态还没从网络读到（空洞）——此时**不跨空洞插值**，直接取距离 `pts_us` 较近的那一端的样本（`t0` 或 `t1`），防止算出错误的过渡姿态。
   - 若 `pts_us` 早于首样本或晚于末样本，钳制到端点样本。
2. 把插值后的四元数 `q` 转为 3×3 旋转矩阵 `R`。
3. 乘以“首帧航向锁定矩阵”（`heading` 补偿）：取首个可用姿态的旋转矩阵 `R0` 计算其水平朝向（航向角，去掉俯仰/横滚），构造一个绕竖直轴的旋转使首帧的水平朝向保持在正前方，右乘/左乘到 `R` 上抵消机体旋转。

**几何效果**：如果把当前眼球/全景观察方向 `v_world` 想成空间中的固定视线，`v_camera = R_offset · Rᵀ · v`（代码在 GLSL 里体现为 `view * local_dir`）会把**相机拍摄时的旋转运动抵消掉**——相机拍摄时向左转头，全景采样方向也相应补偿，使得球面上远处的山、地平线保持在原来的空间方位不动（“holding the world still”）。这就是 DJI 原片里的“地平线增稳 / 超强增稳（RockSteady / HorizonSteady）”在播放器内的离线重放实现。

开关：`OpenFilm::steadied` 原子变量（`insv_film.cpp:141`）：
```cpp
const Matrix view = steadied ? live.view(file, pts_us) : Matrix{}; // 关闭时为 Identity
```
- Godot 设置项：播放菜单 `Stabilization`（`player_menu.gd:5074` 附近，仅当 `insv_steady_available` 即 `can_steady == true` 时显示），持久化在 `settings` 的 `video/insta360_steady`。
- 传递链：`main.gd` → `QuestPlayerPlugin.set_mpv_insv_steady` → `MpvVideoBridge.insvSteady` → `InsvNative.steady` → `Film::steady`。

---

## 7. 双鱼眼拼接的数学原理与 GPU 实现

文件：`native/mpv/insv/insv_lens.h:67-78`（CPU 参考实现）与 `native/mpv/insv/insv_gpu.h:23-33`（GLSL `place()`，两者公式逐字等价，有 host 单元测试互相对拍验证）。

### 7.1 为什么用“反向映射”（光线投射）而不是把源图往全景图里推？

把鱼眼画面上的每个像素映射到全景图（正向映射）会面临像素重叠、覆盖空洞、需要复杂光栅化拼接边界的问题。

本项目采用**反向映射**：输出的是一张规则矩形网格的 **2:1 等距柱状投影图（Equirectangular）**，图上的每个位置 `(u_pano, v_pano)` 唯一对应空间中的一个单位光线方向 `v`。我们只问：**这条空间光线在左边镜头图片的哪个 `(u, v)`？又在右边镜头图片的哪个 `(u, v)`？** 然后用 GPU 纹理采样器（带双线性过滤）直接去采样。这样：

- 没有空洞、天然支持重叠区平滑混合；
- 全部计算可以塞进片元/顶点着色器一趟画完；
- 不需要 CPU 逐像素参与。

### 7.2 第一步：全景坐标 → 空间光线向量

输出纹理横坐标对应经度 `lon ∈ [-π, π]`，纵坐标对应纬度 `lat ∈ [-π/2, π/2]`。

在相机局部坐标系（`x` 右，`y` 下，`z` 正前方）中，单位光线向量为：

```text
p_cam = ( cos(lat)·sin(lon),  -sin(lat),  cos(lat)·cos(lon) )
v     = view · p_cam
```

- `view` 就是第 6 节算出的防抖旋转矩阵（开启防抖时为 `steady_view(pts)`，关闭防抖时为单位矩阵 `I`）。
- 于是全景图的“正前方”（`lon = 0, lat = 0`）对应 `v = (0, 0, 1)`，与第一颗前镜头的朝向一致；`lon = π`（正后方）对应 `v = (0, 0, -1)`，正对第二颗后镜头。

### 7.3 第二步：分别投影到镜头 0 和镜头 1

对镜头 `n`（`n = 0` 或 `1`），计算该镜头局部坐标系下的方向：

```text
d = turn[n] · v
```

其中 `turn[0] = I`，`turn[1] = between`（包含两颗镜头之间的约 180° 相对旋转，因此后方的空间光线 `v` 转进后镜头局部系后，它的 `d.z` 也是正的！）。

记横向投影长度 `across = sqrt(dx² + dy²)`：

- 若 `angular[n] == 0`（普通针孔/薄透镜模型，DJI 不走这条）：`q = d.xy / (d.z + xi[n])`。
- **DJI 走 `angular == 1`（等距角/离轴角模型）**：
  ```text
  θ = atan2(across, d.z)            // 光线偏离镜头光轴的夹角（弧度，0 ~ π）
  q = (θ / max(across, 1e-6)) · d.xy // 方向不变、模长等于离轴角 θ 的二维向量
  ```
  注意此时向量 `q` 的模长 `|q| = θ`（单位是**弧度**，不是像素！）。所以一颗约 200° 视场角的鱼眼镜头，边缘对应 `θ ≈ 100° ≈ 1.745 rad`，恰好解释了为什么标定校验要求 `fx` 在 `side/8 ~ side/2`（`side = fx·θ_max` 时 `fx ≈ side / 1.75 ≈ 0.57·side`，落在校验区间内！）。

### 7.4 第三步：径向多项式畸变 + 切向畸变

接着代入大疆标定的 5 阶奇次多项式畸变系数：

```text
r = |q|² = θ²
scale = 1 + r · (k1 + r · (k2 + r · (k3 + r · (k4 + r · k5))))
// 展开即：scale = 1 + k1·θ² + k2·θ⁴ + k3·θ⁶ + k4·θ⁸ + k5·θ¹⁰
```

- 对 `angular`（DJI）模型，**直接先把 `q` 弯曲**（`insv_lens.h:74` 注释原文：`DJI bends what is already there`）：
  ```text
  q' = scale · q      // 即 |q'| = θ · (1 + k1·θ² + ... + k5·θ¹⁰)
  r' = |q'|²
  ```
  之后令 `scale = 1`，避免后面再重复乘一次。
- **切向畸变（`bent` 模式才非零）**：记二维系数向量 `t = (b1 + b3·r', b2 + b4·r')`（大疆只填了 `b1, b2`，`b3 = b4 = 0`，其余 `prism` 棱镜项也为 0），按经典 Brown 切向畸变公式叠加到 `p = q'` 上：
  ```text
  p.x = q'.x + (r' + 2·q'.x²)·t.x + 2·q'.x·q'.y·t.y
  p.y = q'.y + (r' + 2·q'.y²)·t.y + 2·q'.x·q'.y·t.x
  ```
- **映射回画面归一化 UV**：
  ```text
  u_norm = cx' + fx' · p.x      // fx' = fx / shown, cx' = (cx - edge) / shown
  v_norm = cy' + fy' · p.y
  ```
- 最后乘以 `part[n]`（画幅映射参数）：由于解码器为了硬件对齐，解码输出的 `AHardwareBuffer` 宽度 `desc.width` 可能大于实际可见宽度 `source.width`（`lens` 或 `area` 处理对齐边），GLSL 里还乘了 `part.xy = area` 并加偏移 `part.zw`，把 UV 精确对齐到可见画面的像素区域，防止右侧/下侧被裁边干扰。

> 与 Insta360 模型的差异：Insta360 部分机型使用 `radial`（半径代表固定角度，如 ONE X 的 97° 基准）或含 `xi` 的 Omni-directional 模型（`d.z + xi` 分母），代码通过 `by_angle`（对应 GLSL `angular`）与 `xi` 字段同时兼容两种相机；大疆 `.osv` 固定走 `angular` 角度多项式分支。

### 7.5 第四步：前后半球划分与接缝融合

既然两颗镜头各自覆盖约 180°+，它们合起来覆盖整个球面，并在 **相机正左/正右两侧（90° 和 270° 经线附近）形成两个重叠区**。

在 `Stitcher` 的片元着色器（`insv_gpu.h:71` 附近 `kFragment`）里，拼接逻辑是：

1. **先算两路采样（各自修正）**：把方向 `v` 分别传给 `place(0, v0)` 和 `place(1, v1)`，得到两张图上的 UV 并采样得到颜色 `c0`、`c1`（`v` 会在接缝附近先被 `seam` 表提供的视差角偏移修正，见第 8 节）。
2. **按半球方位选主镜头**：在正前方半球（`v.z > 0`）优先用前镜头画面 `c0`，在正后方半球（`v.z < 0`）优先后镜头画面 `c1`——**两个镜头的交界面正好在经度 ±90° 的接缝环上（即 `v.z = 0`）**。这符合物理直觉：交界面摆在侧面，避开正前方视野中心。
3. **极窄几何过渡带 + 宽范围亮度/雾度预对齐**：
   - 接缝本身的颜色硬混合带非常窄：在 `v.z ∈ [-0.01745, +0.01745]`（约 **±1°**）范围内用 `smoothstep` 平滑过渡 `front` 权重。这么窄是为了**避免宽范围直接叠化导致运动物体“重影/双影”**。
   - 那曝光不同、色温差怎么办？在距离接缝 **±30°** 的大范围内（权重 `near = smoothstep(0, 1, 1 - 2·|v.z|)`），提前对其中一侧画面做**曝光增益与雾度（黑位）校正**，让两张图在接近接缝时颜色已经几乎一样，最后在 ±1° 窄带里合拢就完全看不出缝。
   - 曝光校正曲线使用 `lit(c, by)`（`insv_gpu.h:79`）：
     ```text
     lit(c, by) = c + (by - 1) · c · (1 - c⁴)
     ```
     当乘数 `by > 1` 时，暗部近似线性乘 `by`，而接近 1 的白色 `(1 - c⁴) → 0` 几乎不被放大——**既拉平了阴影亮度，又保证白云/高光不会过曝变灰或溢出**。
4. **缺帧保护**：如果第二路这一帧完全没有可用 buffer（`other` 和 `stale` 都是空），`b.buffer` 为 null，`pair` 标志关闭，后半球画黑而不是拿第一路拉伸冒充（在 `LayerCopy` 路径下，连单路残次帧都不显示，直接丢帧，见第 10 节）。

### 7.6 网格细分与 6 条带实例化绘制（防头显掉帧/掉合成器）

`place()` 涉及 `atan`、多次多项式乘法和矩阵乘，如果放在**每个像素（7680×3840 ≈ 2950 万像素）**的片元着色器里算两遍投影，GPU ALU 开销极大。

作者的优化（`insv_gpu.h:35-37` 注释、`kVertex`）：

- 预计算一张经纬网：经度步长 `0.75°`（一圈 `480` 列），纬度方向细分（`240` 行），把每个网格节点 `(lon, lat)` 的光线方向 `v` 及两颗镜头的采样 UV `place(0, v)`, `place(1, v)` 在**顶点着色器**里算好，作为 varying 传给片元着色器做硬件线性插值。
- 在 0.75° 的网格密度下，鱼眼投影的非线性在格子内部的误差**小于 0.1 个像素**（注释原文：`Between knots the places are off by less than a tenth of a pixel`），但顶点数只有十几万个，比逐像素计算快一个数量级以上。
- 整张网分成 **`kBands = 6` 个水平条带**，用 `glDrawArraysInstanced` 分 6 次实例化提交，而不是一次画完所有三角形。注释说明原因：**防止单次超长 GPU draw 把 PICO 4 等设备的 XR 合成器（compositor）挤过 VSync 刷新周期，导致系统弹“应用无响应/帧超时”**。接缝查找（`SeamWorker`）也因此被放到独立后台线程执行。

---

## 8. 动态接缝校正与曝光补偿：`SeamFinder`

静态标定只能消除镜头安装的几何偏差，但实际拍摄时还有两类问题无法靠出厂标定解决：

1. **近处视差（parallax）**：两颗镜头光心物理上相距几厘米，拍近处物体（如 30 cm 外的手）时，两颗镜头看到的物体位置不同，拼缝处必然错开；拍远处风景时错开又变小。
2. **自动曝光/白平衡/雾度差异**：两颗镜头各自测光，迎面强光下一颗镜头暗一颗亮，或者机身一侧沾灰/起雾。

`native/mpv/insv/insv_seam.h` 的 `SeamFinder` 专门在后台实时估算这两个量。

### 8.1 采样什么数据？

`Stitcher` 在渲染线程里不会直接做 CPU 图像匹配，而是每隔约 **60 ms**（约 15 次/秒）调用一次 `Stitcher::look(...)`（`insv_film.cpp:126`）：

- 在 GPU 上额外画一个很小的**接缝条带（strips）纹理**：宽 `720`（对应环向每 `0.5°` 一列），只截取切缝（90°/270° 经线）两侧各一小条图像的 RGB 值（缩放到很小尺寸，高 `kRows = 135`），包含正反两颗镜头在重叠区的窄条。
- 通过 **PBO（Pixel Buffer Object）+ `glFenceSync`** 异步回读到 CPU（`insv_gpu.h:223-280`），不阻塞 GPU 渲染管线。回调里若上一批还没读完就直接跳过（`Stitcher` 内部只保留最新一次未完成的回读）。
- 条带数据交给 `SeamWorker::give()`（`insv_film.cpp:54`）。后台工作线程消费时，如果队列里又攒了更新的条带，**直接把没来得及处理的旧条带合并丢弃**（`strips` 用 `swap` 替换、`seconds` 时间跨度累加，`insv_film.cpp:56-58`），保证接缝估算永远紧跟最新画面，绝不排队积压延迟。

### 8.2 `SeamFinder` 四步算法

（对应 `insv_seam.h`）

1. **单点匹配 `score`（局部相关性）**：
   - 对环向 720 列中的每一列，在接缝左右两幅条带之间尝试不同的纵向错位量 `shift`（`kFirst = -8`、`kShifts = 89` 等参数划定窗口）。错位一行代表 `0.15°` 的俯仰/垂直方向偏差（或等效几何偏差）。
   - 在每个候选错位上取一个局部小窗口（约 33 行高 × 7 列宽）的像素，计算归一化相关系数与残差，得分越高说明两幅图在这个错位下“看到的纹理越一致”。
   - **约束 `limit`**：默认限制来自 `stick_direction(file)`。对 DJI `angular` 镜头，`stick_direction`（`insv_motion.h:35`）固定返回 `90°`（相机正侧方——也就是自拍杆所在的位置！大疆 `.osv` 的 `djmd`/机身固定安装决定了自拍杆总在侧面接缝方向）。接缝算法禁止把自拍杆附近的画面拉扯错位：在 `limit ± 8°` 范围内不允许视差偏移偏离 0（保持 90° 接缝位置钉死在自拍杆上，利用自拍杆本身在两图中完全对称重叠的特性隐藏拼接缝），离开这个角度越远允许偏移量越大（最大偏移上限约 `99°` 对应的安全边界）。
2. **环形动态规划 `chain`（让整条接缝连续）**：
   - 720 列绕成一个圆环。如果每一列独立取最高分，接缝会变成锯齿状。
   - 使用 Viterbi 风格的环形动态规划：相邻列偏移量变化有小惩罚（`step`），突变有大惩罚（`jump`）。为了消除环起点的偏差，正、反两个方向各跑两圈迭代收敛，再用抛物线插值求亚像素级最优错位，并计算一个置信度 `weight`（该列最优解与平庸解的得分差越大越可信）。
3. **平滑与坡度限制 `smooth`**：
   - 以 `weight` 为权重，解一个带周期边界条件的加权最小二乘平滑方程（代码注释提到 Sherman-Morrison 公式处理环形的非对角项），再施加相邻位置斜率限制和环形高斯模糊，得到一条**丝滑闭合的接缝曲线**。
4. **曝光与雾度估计 `tint`**：
   - 在最终接缝两侧 `±1.5°` 范围内取 11 个采样点，比较两颗镜头在这些点上的 RGB 亮度。
   - 排除过曝（`> 240`）或过暗死黑（`< 20`）的点（那些点携带不了真实曝光比信息），计算对数亮度比 `log((m0 + 8) / (m1 + 8))`。
   - 剔除偏离中位数超过 `0.12` 的异常点（例如恰好飞过接缝的小鸟/人手造成的局部纹理差异），最后得到每列的**颜色增益比 `colour`** 与**黑位/雾度差 `haze`**。

最终产出的 `SeamTable`（`kColumns = 720` 列，每列打包偏移量、增益、雾度等参数）生成一张 `2×720` 的 `RGBA16F` 浮点纹理交给主拼接着色器。

- 如果某次求出来的接缝失效（`look` 返回 false），代码执行 `gl.align(nullptr)` 回到无修正状态（`insv_film.cpp:127`）。
- **Seek 后特殊处理**：跳转进度后画面内容完全变了，旧接缝曲线不能沿用！`OpenFilm::meet`（`insv_film.cpp:125-129`）检测到时间跳变（`since < 0 || since > 1s`）会置 `fresh = true` 并**同步等待**（`seam.take(&table, true)`，最多等 200 ms）新接缝表算出来再画这一帧——防止用户看到“接缝从错位状态慢慢游动归位”的过程。
- **调试开关**：`adb shell setprop debug.vrpp.insv.seam 0` 可以关闭接缝校正，退回在 90° 固定切分的原始效果（`insv_film.cpp:118`），方便对比验证。

---

## 9. 第二路解码、帧同步与 seek/网络协同（`SecondLens`）

这是保证双路画面不撕裂、不音画错位、seek 不卡死的核心工程模块（`native/mpv/insv/insv_stream.h`）。

### 9.1 独立容器读取与 `djmd` 实时旁路

`open_film` 里 `OpenFilm` 拿到的 `input` 是专为 `insv` 打开的 `Input`（`insv_film.cpp:289` 对双轨同文件情形传 `main.take()`），它和 MPV 内部的 demuxer **是两个完全独立的 `AVFormatContext`**：

- **本地文件**：`Input` 底层用 `pread64(fd, ...)` 按绝对偏移读（`insv_input.h`），不共享文件描述符的当前 seek 位置，因此 MPV 读前镜头读到 10 秒处、`SecondLens` 读 `djmd` 读到 5 秒处互不干扰。若传入的是 Android SAF 文件描述符则通过 `fd://N` `dup` 使用，避免重新 open 权限失败。
- **网络文件（HTTP/HTTPS）**：MPV 自己有一条 HTTP 连接；`SecondLens` 的 `Input` 也自己维护一条 FFmpeg HTTP `AVIOContext` 连接：
  - 断线时从 `input.at`（当前已读到的精确字节偏移）用 HTTP `Range: bytes=<offset>-` 自动续传，最多重试 9 次（带退避）；
  - 如果需要向前跳超过 8 MiB，直接关闭旧连接重开新连接，避免拖着旧流空读；
  - 自定义 `interrupt_callback` 同时监听关闭标志、`yield`（暂停让出）以及打开时的 `DiscProbe`（预检取消）标志，保证用户退出播放或取消预检时网络阻塞立刻解除。

`SecondLens::load()` 线程的 `av_read_frame` 循环（`insv_stream.h:108` 起）做分流：

- 包属于第二视频轨（`pkt->stream_index == stream->index`）：放入 `packets` 有界队列供解码线程消费。
- 包不属于第二视频轨，但属于 `djmd` 轨（`notes` 轨道 index）：提取其时间戳换算成影片微秒时间（减去容器起始偏移 `zero`，`zero` 与 MPV 对齐），连原始 `pkt->data` 一起回调给 `LiveAttitude::add`！然后立即 `av_packet_unref`。
- 其它流（音频轨、封面轨）：直接 `av_packet_unref` 丢弃（并设置 `AVDISCARD_DEFAULT`）。

### 9.2 解码细节（`worker` / `run` 线程）

- 解码器用 Android NDK `AMediaCodec`（`AMediaCodec_createDecoderByType` 按 HEVC/H.264 创建），输出 Surface 来自 `AImageReader`：
  - 格式 `AIMAGE_FORMAT_PRIVATE`，usage 为 `AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE`（**保证产出的 buffer 可以直接被 EGLImage 绑定成 GPU 纹理**，不做 CPU 可读拷贝），容量 `kReady + 2`。
- **NALU 格式转换**：MP4 里的 H.264/H.265 包是 **4 字节长度前缀（length-prefixed）** 的 NALU，而 `AMediaCodec` 直接 `queueInputBuffer` 通常需要 **Annex-B start code（`00 00 00 01`）**。代码用 `start_codes` 工具把每个输入包改写为 start-code 格式，并在**每个关键帧（IDR）前重新插入 VPS/SPS/PPS 参数集**（从 `codecpar->extradata` 里用 `hevc_parameter_sets` / `avc_parameter_sets` 提取）。这样即使 seek 后从任意中间 GOP 开始解码、或队列中重同步丢过包，解码器也永远不会因为缺 SPS/PPS 而花屏。
- **Codec 配置参数**：`allow-frame-drop = 0`（关闭 MediaCodec 内部丢帧，丢帧策略由上层 `match` 精确控制），`priority = 0`（实时优先级），`operating-rate` 设为 `min(ceil(fps), 240)`（按标称帧率跑满实时，不做省电降频限制）。
- **代次号 `turn` 防串帧**：每次 seek（`request`/`hint` 触发重定位）都会递增 `turn` 代次号并 `AMediaCodec_flush`。队列里残留的旧包、解码器刚吐出来但属于旧代次的 `AImage` 都会核对代次号后立即释放（`AImage_delete`），杜绝“seek 到 B 点却闪了一下 A 点的第二镜头画面”。
- **静默自愈（`mute` 检测）**：若向解码器喂了包，但连续 700 ms 没有产出任何输出帧，自动再 flush 一次解码器尝试恢复。

### 9.3 Seek 协同：`hint` 提前跳转与 `far/passed` 追赶

当用户在菜单里拖动进度条到 `T`：

1. MPV 开始 seek 前先调 `insv->hint(target_us, kind)`（`mpv_source.cpp:3412` 附近）。`kind` 告诉第二路 MPV 打算落在精确时间 `exact`、之前的 `keyframe` 还是之后的 `next_keyframe`。
2. `SecondLens` 收到 `hint` 立即中断当前读取、按关键帧索引 `keys`（启动时用 `avformat` 的 MP4 `stss` 同步样本表预先构建的有序关键帧时间列表）找到目标关键帧，`av_seek_frame` 跳过去并 flush 解码器——**第二路跟 MPV 同时起跑**，而不是等 MPV 已经开始播了才反应过来。
3. 播放过程中 `match(pts)` 持续监控两路进度：
   - 如果发现第二路缓冲里的关键帧都比当前要的 `pts` 还晚（`far`），或者目标帧已经被跳过/消费过了（`passed`），说明解码器落后了，立即 `request(pts)` 重新从最近关键帧同步。

### 9.4 `match(pts)` 配对状态机

`insv_film.cpp:143` 每次绘制调用 `other = second->match(pts_us, &stale)`（实现于 `insv_stream.h:296` 附近）：

- **目标精度**：`kSame = 1500`（微秒），即两路 `pts` 相差在 **±1.5 ms** 内视为同一帧。
- **消费旧帧**：循环把 `ready` 队列里时间戳早于 `pts - 1.5 ms` 的 `AImage` 弹出并关闭释放（`held` 里保留当前正在用的帧，在下一次替换或关闭时才释放）。若队首落在 `[pts - 1.5ms, pts + 1.5ms]` 区间，将其设为 `held` 并返回其 `AHardwareBuffer` 指针。
- **暂时没匹配上时是否等待**：
  - **连续正常播放**（请求的 `pts` 与上次请求相比前进量在合理范围）：最多等待 **60 ms**（condvar 等解码器出帧）。
  - **Seek 后的第一帧**：本地文件最多等 **2500 ms**；网络流（有预读缓冲）最多等 **8000 ms**（网络慢时给用户缓冲时间，避免前半球先跑后半球黑）。
- **超时兜底**：如果等满超时还没拿到精确匹配帧：
  - 若 `held` 里保存的上一张画面距今在 **1 秒以内**，把它作为 `stale` 返回，`OpenFilm::draw` 用 `other ? other : stale`（`insv_film.cpp:147`）**拿这张最近的旧第二路帧继续拼出完整的球面**，而不是让另一半天空黑闪一下。对于后半球视觉占比很小的边缘畸变区域，瞬间复用上一帧比黑屏自然得多。
  - 如果连 1 秒内的旧帧都没有，则后半球画黑（统计计数 `partial++` 累加，每 120 次打一条 `QuestInsv` 警告日志）。

### 9.5 预读窗口协同与网络卡顿暂停

网络播放时，同一个 `.osv` 被两条 HTTP 连接同时读取，如果不协调会出现两个问题：
1. 两路进度差拉得太大（例如 MPV 读到 5 秒，第二路已经预读到 40 秒），同一批 MP4 字节就要**下载两次**，浪费带宽；
2. 第二路缓冲耗尽时画面卡住，而 MPV 的第一路和音频还在继续放，声画直接撕裂。

解决方案在 `read_reach.h`（`ReadAhead` / `Reach`）与 `Film` 接口的 `short_of_data()` / `beside()`：

- 网络预读预算 `ahead_mib` 由 Kotlin 传入（`MpvVideoBridge.kt` 里取 `maxOf(64, networkCacheMiB / 2)`），换算成预读时间 `network_ahead_seconds(mib)`：当内存预算 `≥ 256 MiB` 时预读 **20 秒**，否则预读 **10 秒**（`insv_film.h:12`）。MPV 自身的 `cache-secs` / `demuxer-readahead-secs` 也被设为与这个秒数一致（`mpv_source.cpp:1323`），两边 buffer 大小对齐。
- **`beside(us)` 尾随约束（leash）**：MPV 主读取器读到哪里（时间 `us`）会告诉 `SecondLens::beside(us)`。对于**同文件共享网络预读**（`ahead.shared = true`，即非双文件模式），`Reach` 用 `leash = MPV 已读位置 + 0.5 秒` 限制第二路读取器不要跑得太远，同时用 `cushion`（恢复阈值）保证落后时能赶上。这样两条连接基本贴着同一字节区间拉流。

**本地回环代理共享字节（避免重复下载的闭环）**：播放器并不是让两条连接各拉各的远端 HTTP。`MediaSources.httpPlayable`（`MediaSources.kt:675-687`）在源地址是 `.insv`/`.osv` 时，会先为远端地址建立一个 `HttpRangeStreamSource`，再通过本地 `127.0.0.1` 流服务 `streams().publish(...)` 发布出一个本地回环地址交给 MPV 和 `SecondLens` 共同读取，并开启 `sharePairedReads`（`MpvVideoBridge.kt:585-587`；当首次以改名文件试探打开、发现确实是同文件双轨时也重开并启用共享读取）。这样两条读取器虽然各自独立 seek/read，底下命中的是同一个本地 HTTP Range 流缓存，同一段 MP4 字节**只从远端下载一次**。
- **饥饿暂停（`short_of_data()`）**：`SecondLens` 若在网络流上连续 **200 ms** 既读不到新包又出不了新帧，就判定 `hungry = true`。`mpv_source.cpp` 的后台循环检查 `insv->short_of_data()`：一旦为真，强制让 MPV `pause = yes` 并置内部标志 `insv_hold = true`，同时向上层 Godot 报告的 `pause` / `paused-for-cache` 状态保持为“缓冲中”（即使第二路导致暂停、MPV 自己的 cache 是满的，UI 也显示加载圈）。等第二路重新攒够 `cushion` 缓冲量后解除 `insv_hold` 自动恢复播放。

---

## 10. 上屏路径：XR 合成层直投 vs 眼缓冲纹理

拼接出来的等距柱状全景图最终有两条上屏路线。

### 10.1 路线 A：LAYER 模式——直接画进 OpenXR 合成层（最高画质）

当 `MpvVideoBridge` 判断当前场景应使用独立 XR 视频图层（`host.layerRequested` 为真）时：

1. 创建一个 `insvWidth × insvWidth/2` 的 `VideoLayerNative` 合成层 surface（`MpvVideoBridge.kt:932` 把 `surfaceWidth` 设为 `insvWidth`、`surfaceHeight` 设为 `insvWidth/2`），并启动 `LayerCopy` 拷贝器，把 `film.handle` 传进去（`LayerCopy` 的 `insv` 参数，在 `MpvVideoBridge` 创建 `LayerCopy` 时传入 `handle`）。若走 `.osv` 且需要 layer 模式，但 `LayerCopy` 创建失败，代码直接 `check(...)` 抛异常（日志/错误提示 `Insta360 panorama needs the layer copy`），绝不退回显示半张鱼眼图。
2. MPV 正常解码第一路帧并投递给 `LayerCopy` 的输入队列。
3. `LayerCopy` 渲染线程执行 `render()`（`LayerCopy.kt:513`）时，第一句就是：
   ```kotlin
   if (insv != 0L) { drawInsv(image, sequence); return }  // LayerCopy.kt:515
   ```
   直接进入 `drawInsv`（`LayerCopy.kt:587`）：
   - 调用 `InsvNative.draw(insv, image.hardwareBuffer, image.timestamp, cropW, cropH, outW, outH, flip)`；
   - 这一步在 **`LayerCopy` 自己的 GL context** 里完成 GPU 拼接，FBO 绑定到合成层 `ANativeWindow` 创建的 `EGLSurface`（内部使用 `0` framebuffer 即默认窗口帧缓冲）；
   - 成功后立刻 `EGL14.eglSwapBuffers` 提交给 OpenXR 合成器（`LayerCopy.kt:601`）。
   - **如果这一帧拼接失败，直接 `return` 丢弃，不 swap！** 注释写得非常明白（`LayerCopy.kt:586`）：  
     `A frame that cannot be drawn is left out: one lens on its own is not what the camera saw.`  
     ——宁可跳一帧保持上一帧完整全景，也绝不让用户看到一颗镜头的画面突然铺满屏幕。

4. **尺寸上限**：`InsvPreflight.outputWidth(panoramaWidth, cap, layer=true)`（`InsvPreflight.kt:107`）决定最终 `insvWidth`：
   - 理论上两颗 3840×3840 镜头拼接的全景分辨率 `panorama_width` 为 `7680`；
   - LAYER 模式上限 **`7680`×`3840`**（`maxLayerWidth`），眼缓冲/Surface 模式上限 **`5120`×`2560`**（`maxEyeBufferWidth`），均再受外部传入的 `cap`（`insvWidthCap`）约束，并向下按 8 像素对齐。
   - 可通过 `adb shell setprop debug.vrpp.insv.width <宽>` 手动覆盖调试。
   - 在 OpenXR 合成器眼里，这个图层就是一个标准的 **Equirectangular 360° Layer**：**由 XR 运行时直接对全景纹理做视线投影，头显转动没有任何二次采样模糊，也不占 Godot 主眼缓冲分辨率**。

### 10.2 路线 B：非 LAYER 模式——MPV 输出纹理 → Godot 360° 全景网格

当不使用独立 XR layer（例如普通眼缓冲渲染、`SurfaceTexture` 路径或部分 PC/预览环境）时：

1. MPV 输出目标 `target` 的尺寸被设为 `out_width = insvWidth`、`out_height = insvWidth/2`（`mpv_source.cpp:2394`），`direct_render = true`。
2. MPV 渲染循环中执行 `mpv_render_context_render`（驱动解码帧推进与选帧），随后走 `mpv_source.cpp:2469-2478` 分支：
   - 从 `MPV_RENDER_PARAM_QUEST_EXPORT` 取到 MPV 刚解码出的第一路原始 `AImage` 与 `AHardwareBuffer`；
   - 读取 `AImage_getTimestamp` 得到精确帧时间戳 `pts`（比容器 packet pts 更准，因为它就是这张解码帧的实际时间戳）；
   - 调用 `insv->draw(first_buffer, pts, width, height, target->fbo, out_width, out_height, false)` 把全景画进 `target->fbo`（MPV 输出纹理，尺寸 `insvWidth × insvWidth/2`）；
   - 画完后立即 `AImage_delete(image)` 归还解码缓冲（`Stitcher::draw` 内部末尾调了 `glFinish()`，保证函数返回前 GPU 已把输入纹理读取完毕，解码器可以安全复用这块 buffer，见 `insv_gpu.h` 注释）。
3. `Film` 类注释明确要求：`draw` 同一时间只能由一个绘制线程调用（`insv_film.h:3`：`Used by one drawing thread (the layer copy, or the source's own renderer) at a time`），LAYER 与非 LAYER 不会同时画同一个 handle。
4. MPV 侧上报的视频尺寸也会被改写（`mpv_source.cpp:2594`）：`ticket.width` 改为 `film.panorama_width`（`2 × track_width`），`height` 相应为一半——所以 Godot 拿到的 `video.size`、截图、媒体元数据全都是拼接后全景的尺寸（例如 `7680×3840`），不会误以为是方形单镜头。

### 10.3 Godot 侧怎样把它显示成 360°

Godot 根本不需要知道“大疆”“双路解码”这些细节，它收到的就是一张标准的 2:1 等距柱状视频纹理：

- `app/godot/scripts/media_naming.gd:37`：`insta360()` 判断文件名/格式属于 `insv`、`lrv` 或 `osv`。
- 在 `from_name`（`media_naming.gd:45` 附近）以及播放器布局初始化（`mpv_video_display.gd:3888` 写入 `_layout_pending = {"geometry": Geometry.Geometry.EQUIRECT_360, "stereo": false}`）中，只要识别为 Insta360/DJI 全景原片，就**强制覆盖默认几何参数**：
  ```gdscript
  geometry = Geometry.Geometry.EQUIRECT_360   # 值为 3
  stereo   = false                      # 单目（2D）360° 全景，不左右分屏
  ```
- **为什么是 `stereo = false`？** 大疆 Osmo 360 两颗镜头一前一后背对背，拍的是**同一个位置的单目环境（360° 环绕）**，不是左右眼立体视差（VR180 3D 那种左右眼各一画幅）。所以拼接结果是 **2D 单目 360° 全景**——左右眼看到的是同一张全景球面，但你转头可以看到任意方向的空间。这与“3D 立体 VR180”有本质区别。
- `mpv_video_display.gd:4360` 合并 `insv` 标记与原生全景宽度到 `media.format`；`media_facts.gd:145` 在详情面板展示**拼接后的全景分辨率**而非单镜头宽。
- 不兼容的功能自动关闭：由于画面来自 GPU 拼接而非普通 3D 视频层，Alpha 抠图/背景透明图层路径在 `insta360_recording()` 为真时被禁用（`mpv_video_display.gd:6618` 附近 `alpha_blend` 返回 false）。

---

## 11. 预检、回退策略与错误处理矩阵

DJI `.osv` 的“能不能回退”是由**文件名形态**严格决定的，核心代码在 `MpvVideoBridge.kt:882-891`：

```kotlin
// MpvVideoBridge.kt:879-891
// Insta360 originals: found by name, then by the calibration in the file. The other lens gets a
// decoder of its own; what cannot be stitched says so, since a raw lens picture is no fallback.
val insvNamed = !iso && !mirror && InsvPreflight.candidate(uri, resolved, path, documentName, folder?.name.orEmpty())
val film = if (insvNamed || (folder != null && InsvPreflight.renamed(folder.name))) {
    try { openInsv(app, session, path, folder, insvNamed, tlsCaFile, proxyUrl, startMs) ?: return@post }
    catch (refused: PlaybackFailureException) {
        if (insvNamed) throw refused
        host.insvAheadMiB = 0
        null // a flat clip of the camera, or something else by that name
    }
} else null
```

### 11.1 三类文件的入口决策

1. **原生扩展名文件（`.osv` / `.insv` / `.lrv`，`insvNamed = true`）**：
   - 进入 `openInsv` 拼接流程。
   - 只要 `openInsv` 最终抛出 `PlaybackFailureException`，`catch` 里第一句 `if (insvNamed) throw refused` 就**原样上抛，绝不回退普通 MPV 单镜头播放**。
   - 这就是源码注释 `what cannot be stitched says so, since a raw lens picture is no fallback` 的含义：一颗镜头的原始鱼眼画面根本不是全景原片的合格替代品。
2. **改名文件（扩展名是 `.mp4`/`.mov`，`insvNamed = false` 但 `InsvPreflight.renamed` 为真）**：
   - 例如把 `CAM_20200101120000_0001_D.OSV` 改成了 `..._D.mp4`。播放器抱着“试探一下”的心态进 `openInsv`。
   - 如果拼接失败，`catch` 捕获异常后把 `host.insvAheadMiB = 0` 并令 `film = null`，继续走下面**普通 MPV 单路播放**流程。
   - 为什么允许这类文件回退？注释解释了：`a flat clip of the camera`——大疆/Insta 相机的**普通平面视频**命名里同样可能带 `CAM_`/`VID_`（它们本来就不是双鱼眼），只是扩展名恰好是 `.mp4`，所以对“改名文件”允许安全回退。
3. **其它普通文件**：连试探都不试探，直接普通 MPV 播放。

### 11.2 `openInsv` 内部的逐级尝试顺序（`MpvVideoBridge.kt:527-599`）

进入 `openInsv` 后，按以下顺序尝试，任何一步成功即返回：

1. **主文件双路拼接**：调用 `once(main, other, dual)`（内部调 `InsvNative.open`，其中 `named` 参数就是上面的 `insvNamed`——对改名文件 `named=false` 时，`open_film` 在 `insv_film.cpp:241` 不会把 2:1 宽幅导出片当成未拼接原片，只认正方形双镜头画幅）。
   - 若主文件被判为“只有一颗镜头”且 `other` 为空（`one_lens`），调用 `otherName` / `beside` 在同目录自动搜寻另一颗镜头的配套文件（例如 Insta 的 `00`/`10` 对名规则，`InsvPreflight.otherLens`），找到就带上 `other` 再试一次（`MpvVideoBridge.kt:580`）。
   - 若是可重试的读取类错误（`unreadable`、`other_unreadable`）且用户未关闭播放器，会再重试一次 `once`（`:581`）。
   - 若这次打开时 `named=false`（改名试探）且发现其实是“同文件双轨”（`value.twoTracks && !value.twoFiles`），会关闭刚才的句柄、开启 `sharePairedReads(main)`（本地回环代理共享读取）后重新 `open`（`:585-588`）。
2. **低清预览文件兜底 `preview()`**（`MpvVideoBridge.kt:592-593`）：
   - **触发条件严格限定**：必须 `dual` 开启，且失败的 `reason` ∈ `{ second_decoder, one_lens, other_unreadable }`。
   - 注意 **`layout` 和 `calibration` 失败不会走 `preview()` 回退**！布局不符或标定不认识时直接报错，不会悄悄改放低清预览。
   - `preview()` 在同目录 `InsvFolder` 里找相机自带的低清预览文件（`LRV_...` 等命名，`InsvPreflight.previewOf`），以单镜头模式（`dual=false`）打开。成功后标记 `preview = true`；如果是因为缺第二颗镜头（`one_lens`）触发的兜底，还额外置 `lensMissing = true`（上层据此提示用户缺失了另一颗镜头文件）。
3. **抛出映射后的错误**（`MpvVideoBridge.kt:595-598`）：若以上全部失败且非用户主动关闭，构造 `Refused`（缺第二镜头时附上 `lensSearch` 统计信息——只记录计数和 yes/no，不泄露具体文件名），调用：
   `InsvPreflight.failure(refused, host.remote, InsvPreflight.dji(name) || InsvPreflight.dji(path))`
   包装成 `PlaybackFailureException` 抛出。

### 11.3 原生 `reason` → 播放错误码精确映射（`InsvPreflight.kt:36-44`）

| 原生 `reason` | 原生侧含义 | `dji = true` 时错误码 | `dji = false` 时错误码 |
| --- | --- | --- | --- |
| `unreadable` | 打不开容器、IO 读取失败、首条 `djmd` 读不出 | `unknown_format`（本地）/ `stream_interrupted`（网络） | 同左（完全一致） |
| `second_decoder` | 第二路硬解码器不可用 / `dual=false` / `AMediaCodec` 创建或配置失败 | **`osv_decoder`** | `insv_decoder` |
| `layout` | 视频轨数/画幅比例不符（非正方形等） | **`osv_unsupported`** | `insv_unsupported` |
| `calibration` | `djmd` 标定解析失败、参数越界、两镜头非背对背 | **`osv_unsupported`** | `insv_unsupported` |
| `one_lens` | 单镜头方画幅且找不到配套第二镜头文件 | **`osv_unsupported`**（除非已被 preview 兜底接住） | `insv_one_lens` |
| `other_unreadable` | 配套第二镜头文件打不开 | **`osv_unsupported`**（除非已被 preview 兜底接住） | `insv_one_lens`（本地）/ `stream_interrupted`（网络） |

> `dji` 的判定是 `InsvPreflight.dji(name) || InsvPreflight.dji(path)`（`MpvVideoBridge.kt:598`）：只要显示名或路径有一个以 `.osv` 结尾就按 DJI 归类，所以即便文件名被改过，`dji` 判定依然可能为 true。

单元测试对这套映射有明确断言，可直接对照：
- `InsvPreflightTest.kt` 的 `aDjiFileIsNotToldAboutInstasFiles`（`:42-49`）：断言 `calibration`、`layout`、`one_lens` 全部映射为 `osv_unsupported`，`second_decoder` 映射为 `osv_decoder`，`unreadable` 映射为 `unknown_format`（本地）/`stream_interrupted`（远程）。
- `aRefusalKeepsItsReasonForTheViewer`（`:23-35`）：断言非 DJI 的错误码映射（`insv_one_lens`、`insv_decoder`、`insv_unsupported`、`stream_interrupted`、`unknown_format`）。

Godot 侧错误文案（`app/godot/scripts/playback_errors.gd:74-75`）含义：
- **`osv_unsupported`**：提示当前播放器不认识这份 DJI 文件的双镜头参数，请发送样片或下载链接到支持邮箱（`ffskyteam@gmail.com`）以便适配支持；在此之前请使用 DJI Mimo App 将其导出为 360° 视频。
- **`osv_decoder`**：提示本头显无法同时解码这份 DJI 视频的两颗镜头画面，请改用 DJI Mimo App 导出为 360° 视频后再播放。

### 11.4 常用调试属性（`adb shell setprop`）

| 属性 | 作用 | 代码位置 |
| --- | --- | --- |
| `debug.vrpp.insv.dual` | 设为 `0` 禁用第二解码器（`dual=false`） | `MpvVideoBridge` `openInsv` 中读取 |
| `debug.vrpp.insv.width` | 强制指定拼接输出全景宽度（有效范围 1024~8192，向下 8 对齐） | `MpvVideoBridge.kt:894` |
| `debug.vrpp.insv.seam` | 设为 `0` 关闭 `SeamFinder` 动态接缝校正，退回 90° 固定切分 | `insv_film.cpp:118` |

---

## 12. 画质、限制与本 fork 自定义功能的交互

### 12.1 与“普通 MP4 播放”不同的行为特征

1. **全景拼接路径整体绕开 MPV 画质滤镜链**：`MpvVideoBridge.kt:897` 在 `insv` 打开成功后直接设置 `host.quality = false`（注释：`the copy draws the panorama in place of the picture settings' work`）；`LayerCopy.kt:586` 注释也明确指出 `The picture settings do not apply.`——合成层路径是把解码器的 `AHardwareBuffer` 直接交给 GPU 着色器做几何投影与接缝亮度对齐，不经过 MPV 内部的 `brightness/contrast/saturation/sharpen` 等滤镜链。所以播放 `.osv` 原片时，部分画面精细调节项可能不生效（或行为与非拼接路径不同），这是管线结构决定的。
2. **2D 单目全景而非 3D**：拼接结果是 `mono`（`stereo=false`）的 360° 空间。它提供完整的头部位姿环顾（你转头看周围，环境不动），但没有双眼立体深度（不像 VR180 3D 那样有前后纵深视差）。
3. **延迟与算力开销**：每帧要比普通视频多做一次 6K 硬解 + 一张最高 7680×3840 的全景渲染 + 每 60ms 一次的接缝匹配。这也是作者把接缝匹配放后台线程、把投影放到顶点网格算、分 6 个条带提交 draw call 的原因——目标是在 Quest / PICO 上跑满 60/72/90Hz 不掉 XR 帧。
4. **文件完整性要求高**：大疆相机录制中断（断电/拔电池）可能导致 MP4 的 `moov` 索引未正常写完。由于 `open_film` 依赖 FFmpeg MP4 demuxer 建索引（`video_tracks`、`notes_track` 要求 `avformat_index_get_entry` 存在），未正常封装的 `.osv` 很可能报 `layout` 或 `unreadable`。这类文件需要先修复 MP4 moov 索引才能播放。

### 12.2 与本 fork 本地自定义（MR 调光 / 3DoF）的关系

本 fork 合入上游 0.20.12 时完整保留了本地自定义，它们在 `.osv` 播放时的关系如下：

- **MR 相机层调光**（`xr_display.gd` 的 `_apply_passthrough_dim` 与 `dim_backdrop`）：
  - 当开启现实透视（Passthrough）看全景原片时，调暗的是**现实世界相机层**（FB passthrough 的 `texture_opacity_factor` 或眼缓冲调光罩），而不是全景视频图层本身。
  - 若 `.osv` 走 **LAYER 合成层路径**，全景画面在 OpenXR 视频图层里，眼缓冲里的 `dim_backdrop` 黑罩在 `layer == true`（存在视频合成层）时被本地代码显式关闭（`var veil := dim and not layer and not bcs`），不会把视频图层盖住变黑；而 FB 相机层不透明度滤镜只作用现实摄像头，因此“调暗房间环境、保持全景原片全亮浮在半空”的效果可以正常共存。
  - 反之若 `.osv` 走**非 LAYER 的眼缓冲路径**，全景图绘制在眼缓冲画面内部，此时 MR 环境光调光与画面本身的亮暗由各自参数独立控制。
- **3DoF 无位置追踪回退**：`.osv` 播放后由 Godot 全景相机控制视线，本地保留的 `_head_orientation_tracked()` / 3DoF 参考空间回退只影响头显自身追踪状态判断，与原生层 `SecondLens` 的视频解码/拼接完全解耦，互不干扰。

---

## 13. 对比早期方案文档与 Insta360 `.insv` 的复用边界

`pd/大疆OSV格式支持开发方案.md` 是 fork 早期调研 OpenOSV 时写的方案设想。0.20.12 官方落地的实现与它有几处关键路线不同，理解这点能避免后续维护误读：

1. **不依赖 OpenOSV 运行时库**：官方完全没有链接 OpenOSV。`djmd` protobuf 解析（`osv_format.h`）只有约 200 行纯 C++ 手写 wire 解析，针对一代/二代机型的字段路径精确编写，零第三方重依赖、好审计、易跨 ABI 编译。
2. **双路共享同一套拼接框架**：`Film` / `OpenFilm` / `Stitcher` / `SecondLens` 最初是为 Insta360 `.insv` 写的。DJI `.osv` 加入时，**把“标定与姿态来源”抽象成了两个分支**（`insv_film.cpp:258-264`）：
   - 有 `djmd` 轨 → `parse_osv` 从首条 `djmd` 提取镜头模型并初始化 `OsvMotion` + `LiveAttitude`；播放时 `LiveAttitude` 实时吃 `djmd` 包，走 `steady_view` 姿态防抖；
   - 没有 `djmd` 轨 → 走 Insta360 原有的 MP4 trailer `parse()` 解析 `insv` 尾标与 `calibration`/`gyro`，姿态逻辑沿用 Insta360 自身体系。
   - 接缝方向 `stick_direction` 也针对 DJI 做了特判（DJI `angular` 固定自拍杆方向 `90°`），其余 `SecondLens` 硬解、`Stitcher` GPU 投影、接缝 `SeamFinder` 完全复用。
3. **对 DJI 原片比对非 DJI 更严格的“防退化”策略**：Insta360 单轨/标定异常时部分情况允许走普通回退，而 DJI `.osv` 在 `InsvPreflight.failure` 与 `openInsv` 中被明确锁定——宁可报错让用户去 DJI Mimo 导出标准全景 MP4，也不给半颗镜头的错误画面。

---

## 14. 开发方案：改装 Osmo 360“双镜头前置”拍 VR180 原片直接播放

> **适用对象**：将大疆 Osmo 360 物理改装为**两颗镜头同向朝前**（而非原厂背靠背）拍摄的玩家。改装机拍出的仍是双轨 `.osv` 原片（两个镜头各自录一路方形鱼眼视频，外加 `djmd` 数据轨），希望**不经过 DJI Mimo 导出**，直接在头显内以真正的 **VR180 立体全景（左右眼独立画面）** 播放。  
> **前置假设**：改装机固件仍能正常录制 2 条视频轨的 `.osv`（若改装后只能录 1 条或完全不出 `djmd` 轨，需先看第 14.7 节用附录脚本实测样片）。  
> **兼容性承诺**：本章方案所有新增逻辑都由独立的 `vr180` 模式标志隔离；标志关闭（默认）时，原装背靠背 360° 播放链路零改动。

### 14.1 一句话方案

保留现有的“MPV 解第一路 + 自研 `SecondLens` 解第二路 + 按 `pts` 配对 + GPU 零拷贝”的整条双路解码骨架（这部分对改装机完全通用）；把**投影拼接层**从“背靠背拼一个 360° 球”换成**“双目分别投影成两张 180°×180° 半球图，左右并排画成一张 SBS 的 2:1 帧”**；再让 Godot 按播放器**现成的 VR180 几何（`HALF_EQUIRECT`）与左右立体模式（`stereo_sbs = true`、`top_bottom = false`）**去渲染。

最关键的优势是：**SBS VR180 整张图的宽高比也是 `2:1`！** 左半张正方形（`W/2 × W/2`）是左眼、右半张正方形（`W/2 × W/2`）是右眼。因此播放器现有的输出尺寸契约（`insv_width × insv_width/2`、`surfaceWidth × surfaceWidth/2`、MPV `ticket.width / height`）**一行都不用改**——同一张 2:1 位图在 360° 模式下代表一颗球，在 VR180 模式下代表左右两只眼。

### 14.2 改装 VR180 与原装 360° 的本质区别

| 维度 | 原装背靠背（0.20.12 现状） | 改装双前置（本方案目标） |
| --- | --- | --- |
| 两颗镜头光轴关系 | 相差约 180°（背对背） | 同向朝前（光轴夹角接近 0°，可能有轻度内八） |
| 物理成像内容 | 拼起来覆盖整个 360° 球面，重叠仅在侧面接缝 | 两颗镜头拍的是**同一空间区域的左眼视差图与右眼视差图** |
| 外参（安装方向） | 信任 `djmd` 的 `place`（强制校验 `between.m[8] <= -0.9`） | `place` 可能是旧固件残留的背靠背值，**不可信**；必须允许**外部覆盖左右镜头外参** |
| 内参（`fx,fy,cx,cy,k1..k5`） | 来自 `djmd` 标定块 | **镜头玻璃没换，内参依然有效**，继续从 `djmd` 读（可预留外部覆盖） |
| 跨镜头混合/融缝 | 需要（接缝处 ±1° 融合 + `SeamFinder` 视差对齐） | **绝对禁止跨镜头采样与融合！** 左眼只采左镜头图、右眼只采右镜头图，否则双目视差被抹平成“假 2D”或出现串扰 |
| 陀螺仪防抖 `live.view` | 用拍摄姿态反向旋转视线让地平线不动（增稳） | **默认关闭（`view = Identity`）**：VR180 每眼只有前方半球，若按拍摄时的转头姿态去反向补偿视线，转头稍大（超过画幅余量）就会露出黑边或天地翻转。且左右眼**绝不能独立旋转** |
| 输出位图含义 | 单张 2:1 全景球面图 | 左半 = 左眼 180° 图、右半 = 右眼 180° 图（SBS） |
| Godot 渲染几何 | `geometry = EQUIRECT_360 (3)`, `stereo = false` | `geometry = HALF_EQUIRECT (1)`, `stereo_sbs = true`, `top_bottom = false` |

### 14.3 现有代码的 5 个硬性阻断点（及对应改造落点）

直接把改装机文件喂给现在的代码会卡在 5 处：

1. **标定解析强制拒绝非背对背**（`native/mpv/insv/osv_format.h:162`）：  
   `parse_osv` 硬编码 `between.m[8] > -0.9` 就返回 false（两光轴夹角必须 ≥ 约 154°）。若改装后固件重标定把 `place` 也改成了同向，直接报 `calibration` 错误。
2. **镜头外参默认套用背靠背 `turn`**（`osv_format.h` 中 `lens[0].turn = Identity`、`lens[1].turn = between`）：  
   改装后两颗镜头并不背靠背，必须允许用外部配置的旋转矩阵替换 `lens[i].turn`。
3. **拼接器按半球二选一并跨镜头融缝**（`native/mpv/insv/insv_gpu.h` 的 `kFragment` 和 `insv_seam.h` `SeamFinder`）：  
   现有片元着色器用 `v.z > 0` 选前镜头、`v.z < 0` 选后镜头，并在侧面 90° 处融合、`SeamFinder` 强行拉拽对齐。放到 VR180 上：正前方全变成前镜头画面，左右眼没有独立视差；接缝匹配还会错误拉扯左右眼图像。
4. **全向增稳 `live.view` 破坏 180° 有限画幅**（`insv_film.cpp:141`）：  
   360° 球面上旋转视线只是换角度看球，画面不会丢；VR180 每眼只覆盖前方 180°，若拍摄时相机左右转了 30°，全向增稳把视线拉偏 30° 就会露出黑边或与头显参考系冲突。
5. **Godot 按 `insv` 标志强制 360° 单目渲染**（多处）：  
   - `app/godot/scripts/mpv_video_display.gd:3887-3888`：只要 `media.format.get("insv") == true` 且未显式指定 `geometry`，强制写 `EQUIRECT_360, stereo = false`。  
   - `app/godot/scripts/media_naming.gd:37, 45`：`insta360()` 把 `.osv` 归为 insta360，`from_name` 在打开初期也会按 360° 预设几何。  
   - `video_layout_match.gd:79`、`media_facts.gd:145`、`media_info_page.gd:201` 也按 360° 全景逻辑做布局匹配和宽度显示。

---

### 14.4 总体架构与模式判定：首次自动识别，后续按上次选择

**设计目标（面向普通用户）**：普通用户不需要创建 JSON 文件、不需要进特定目录放配置文件、也不需要敲任何 `adb` 命令。用户拿到改装片直接点开播放即可；若首次自动识别有偏差，用户在菜单里手动切换一次类型，播放器会记住这次选择，下次打开同一文件直接按上次选择播放。

#### 14.4.1 架构：只新增一条 VR180 渲染支路，360° 原路零改动

~~~text
                        .osv 双轨文件
                              │
        ┌─────────────────────┴─────────────────────┐
        │  Godot 查现有按文件模式记忆 mode_memory   │
        │  （以文件 local_uri 为键，播放器已有机制） │
        └─────────────────────┬─────────────────────┘
                              │
        ┌─────────────────────┴─────────────────────┐
        │ A. mode_memory 有该文件历史记录？         │
        └──────┬─────────────────────────┬──────────┘
             有（非首次打开）              无（首次打开该文件）
               │                             │
               ▼                             ▼
   按上次记录的几何推出模式：         原生执行“首次自动识别”（只跑一次）：
   HALF_EQUIRECT → "vr180"             ① djmd 标定外参光轴夹角判别
   其它显式记忆   → "vr360"             ② 不够明确则解两路首帧做重叠相关性
               │                       ③ 低置信度保守回退 vr360（保护原片）
               │                             │
               └─────────────┬───────────────┘
                             ▼
          把模式（"vr180" / "vr360"）经 open 参数传给 openInsv
          原生 Film 在 open 时固定按该模式拼接输出：
          · vr180：画 VR180 SBS（左半左眼、右半右眼，2:1 纹理）
          · vr360：走原有 360° Stitcher（完全不改）
          并将实际所用模式回传 Godot（media.format.insv_vr180）
                             │
                             ▼
          Godot 按该模式配对默认显示几何并写入 mode_memory：
          · vr180 → HALF_EQUIRECT + stereo_sbs=true（180° + SBS）
          · vr360 → EQUIRECT_360  + mono（原 360° 默认）
                             │
                             ▼
   播放后用户手动用“Video mode”改类型 → 更新 mode_memory，
   若导致目标模式与当前原生拼接不一致 → 用现有 _reopen_at 按新记忆重开，
   立即生效且下次打开直接命中“上次选择”，不再重复识别。
~~~

**设计要点**：
- 原生 `Film` 在 `open` 创建时模式就定死了（`Vr180Stereo` 或 `Sphere360`），会话内不切换拼接算法。同一文件下次以什么模式打开，由 Godot 已有的 `mode_memory` 记录决定；`mode_memory` 没有记录才触发一次自动识别。
- 共用底层：MPV 第一路解码 + `SecondLens` 第二路硬解 + `match(pts)` 帧配对 + seek `hint` + 网络饥饿暂停**完全复用**。
- 不依赖用户手动创建任何标记文件，也不依赖全局一刀切开关（避免同目录改装片与普通 360° 原片互相误伤）。

#### 14.4.2 “首次自动识别 + 后续按上次选择”的完整判定规则

##### A. 后续打开（`mode_memory` 有记录）：直接用上次选择，跳过识别

播放器已有按文件记忆显示模式的机制（`mpv_video_display.gd:4245 _remember_mode()`，键为文件 `local_uri`，保存 `{geometry, stereo_sbs, ...}`）。本方案把它的作用从“只记显示”延伸为“同时决定下次原生按什么模式拼接”：

1. **Godot 发起 `open_local` 时**：查 `mode_memory` 是否已有该 `local_uri` 的记忆。若有，把对应的初始模式字符串（`"vr180"` 或 `"vr360"`）作为可选参数传给插件打开接口（`open_mpv_video` → `MpvVideoBridge` → `InsvNative.open` 新增可选参数 `initialMode`）。  
   - 映射规则：记忆的 `geometry == Geometry.Geometry.HALF_EQUIRECT` → `"vr180"`；显式存在的其它 `geometry` 记录 → `"vr360"`。  
   - 为保证传参在 `openInsv` 之前拿到，Godot 在调插件 `open_mpv_video` 前把该值放进打开参数字典即可（不需要 Kotlin 去读 Godot 的配置文件）。
2. **Kotlin `openInsv` / 原生 `open_film`**：  
   - 收到非空的 `initialMode`（`"vr180"` 或 `"vr360"`）→ **直接按指定模式 `open` `Film`**，不再做首帧相似度判别，打开速度和普通片一致，结果与上次选择 100% 一致。
   - `open` 返回 JSON 里带上实际模式 `"vr180": true/false`；Godot 据此设置默认 `geometry` 与 `stereo_sbs`，避免显示层和拼接层错位。

##### B. 首次打开（`mode_memory` 无记录）：原生自动识别一次

首次打开时 `initialMode` 为空。原生在 `openInsv` 阶段（拿到标定后、出首帧前/首帧时刻）按以下顺序自动判定：

1. **第 1 步：标定外参光轴夹角（0 额外解码开销，毫秒级）**  
   用宽松的 `allow_parallel = true` 解析 `djmd` 首包（若有 `place` 字段 28 四元数），计算两颗镜头光轴夹角对应的 `between.m[8]`：
   - 若 `m[8] > 0.5`（两光轴夹角 < 60°，明显同向）：**直接判为 `vr180`**（原装背靠背绝不满足）。即使两颗镜头有 10°~20° 内八或 15° 俯仰也能可靠命中。
   - 若 `place` 缺失、无效或 `m[8] <= 0.5`（含固件未重标定导致 `place` 仍是背靠背的情形 A）→ 进入第 2 步。

2. **第 2 步：双路首帧“正前方向重叠相关性”检测（处理情形 A：固件 `place` 仍是背靠背残留）**  
   - **物理依据**：平行朝前的两颗镜头，各自画幅中心区域（以正前方为中心 ±20°）看到的是**同一个场景**，只差几厘米的基线视差；背靠背的两颗镜头，各自画幅中心看到的是**相差 180° 的两个完全不同方向**。
   - **实现方法（轻量、不阻塞主线程）**：  
     a) 两路解码器在首帧出图时本来就各解出了一个 `AHardwareBuffer`（不需要为识别额外解码文件其它位置）。在 `Film` 自己的 EGL 上下文里，用一个微型离屏 shader 把两路首帧各投影到一张 **24×24 的 `RGBA8` 小纹理**（shader 直接用该镜头的内参多项式，从**以镜头局部正前方为中心 ±20°** 均匀采 24×24 个亮度值；**这里不乘固件 `place` 的 turn，只用内参朝正前方采样**）。  
     b) 用 PBO + `glReadPixels` 读回这 2×576 个亮度值（不到 3 KB 数据，回读耗时 < 1 ms）。  
     c) 为容忍左右镜头模组物理安装的微小横滚/旋转差，把右镜头 24×24 网格分别旋转 **0° / 90° / 180° / 270°**，并在 **±2 格位移**范围内平移搜索，取其中最大的 **Pearson 相关系数 `ρ_max`**（约 5 万次浮点乘加，CPU 耗时 < 1 ms）。  
     d) **防纯色/黑场误判规则**：若左或右网格的像素标准差 `< 4.0/255`（例如正对纯白墙面、全黑镜头盖），不采信相似度，直接回退 `vr360`。
3. **第 3 步：阈值与保守回退**  
   - `ρ_max >= 0.80` → 判为 **`vr180`**；
   - `ρ_max <= 0.50` → 判为 **`vr360`**；
   - 中间模糊区间（`0.50 < ρ_max < 0.80`）或识别过程超时（例如总预算 300 ms 内未完成）→ **一律保守判为 `vr360`**（保护普通原装 360° 原片绝不被错误拼成 VR180）。
   - 阈值 `0.80 / 0.50` 定义在 C++ 常量中，后续实测样片积累分布后可微调。开发者如需临时强制测试某模式，可用 `adb setprop debug.vrpp.osv.vr180 1/0`（仅作开发调试旁路，普通用户流程完全不涉及）。

##### C. 识别结果落地与记忆闭环

- 原生 `open` 完成后，返回 JSON 中的 `vr180` 与 Kotlin `film` 状态一起上报到 Godot `media.format.insv_vr180`。
- Godot 在设置默认布局处（`mpv_video_display.gd:3887`）**按实际原生模式设置**，而不是凭文件名猜：
  - `insv_vr180 == true` → `_layout_pending = {"geometry": HALF_EQUIRECT, "stereo": true}`（`stereo_sbs` 自动为 true）；
  - `insv_vr180 == false` → 保持现有 `EQUIRECT_360` + 单目。  
  由于布局在首帧显示前（`_waiting_first` 阶段）就已确定，用户第一眼看到的就是正确画面，不会闪现错误布局。
- 紧接着调用现有的 `_remember_mode()`，把这次模式（`geometry` 等）写入 `mode_memory`。**至此该文件从“首次自动识别”正式转入“后续按上次选择”**——下次打开直接走 A 流程，又快又稳定。

---

#### 14.4.3 手动切换、识别纠错与现有类型切换的配合

普通用户唯一可能用到的操作就是菜单里现有的“Video mode”按钮，不需要理解任何配置概念：

1. **手动切换如何与记忆闭环（纠错场景）**：  
   如果首次自动识别判错了（或用户就是想换一种方式看），用户在菜单里点 `180°` 或 `360°`：
   - `set_projection(...)`（`mpv_video_display.gd:3604`）会更新 `geometry`、调用 `_remember_mode()` 把新选择写入 `mode_memory`，然后调 `_request_revision()`。
   - **关键一行判断**（加在 `set_projection` 末尾或处理 `insv` 布局处）：当 `bool(media.format.get("insv", false))` 为真时，计算目标模式 `want_vr180 = (geometry == Geometry.Geometry.HALF_EQUIRECT)`；若 `want_vr180 != bool(media.format.get("insv_vr180", false))`（即用户选的目标几何和当前原生拼接模式不一致），调用**现有的** `_reopen_at(-1, true, "insv_mode_switch")`（`mpv_video_display.gd:8443`，自带保留当前播放位置、倍速、视角重新打开当前文件的逻辑）重开一次。
   - 重开时走 A 流程（`mode_memory` 刚存下了新选择）→ 原生 `Film` 按新选择拼接、Godot 按新选择显示，画面立即正确；**下次打开该文件也直接按这个新选择播放**。
   - **好处**：不需要加任何 `set_vr180` 原生热切换 JNI、不需要在 `main.gd` 里手动拦截按钮，完全通过 `mode_memory` + 现有 `_reopen_at` 一个回路闭环。
2. **同一模式下的其它菜单调整仍然即时生效（不重开）**：  
   只改 `stereo_sbs`（如 `mono` 与 `SBS` 切换）而不改 `geometry` 时，走原生的 `revise()`（`MpvVideoBridge.kt:1160`）**不重开文件**、带 `mode_transition` 平滑过渡；若 `geometry` 切换到了与当前原生拼接模式不匹配的目标（如 `vr180` 下点 `360°` 切到 `vr360`），则触发上面的 `_reopen_at` 真正切成对应拼接并写入记忆。
3. **MR 透视开启时的现有守卫（保留或按需放开）**：  
   `set_projection` 在 `vr_passthrough.active()`（`:3605`）时会直接 return。首次打开的默认配对在布局初始化里完成，不受该守卫影响；若开着 MR 透视想手动切 `180°/360°` 没反应，属播放器现有透视模式保护行为（普通 VR180 视频也如此）。如需让改装片在透视下也能切，把 `:3605` 守卫对 `osv_vr180` 或所有 `insv` 放开即可。

### 14.5 投影数学与 GPU 着色器方案

#### 14.5.1 播放器现有的 VR180 纹理约定（已核实代码）

1. **几何枚举**：`app/godot/scripts/video_geometry.gd:3` 定义 `Geometry.HALF_EQUIRECT = 1`；`video_geometry.gd:6` 的 `hemisphere(..., span = PI)` 生成 180°×180° 半球网格，视线约定 **x 右、y 上、-z 正前**。
2. **左右眼 UV 打包**：`app/godot/shaders/video_coordinates.gdshaderinc:94-106` 的 `color_uv()`：
   - 当 `stereo_sbs == true` 且 `top_bottom == false` 时：
     `eye = swap_eyes ? 1 - eye_index : eye_index`  
     `uv.x = per_eye_uv.x * 0.5 + float(eye) * 0.5`，`uv.y = per_eye_uv.y`。
   - 因此 **逻辑左眼（`eye = 0`）采左半部分 `u_tex ∈ [0, 0.5]`，逻辑右眼（`eye = 1`）采右半部分 `u_tex ∈ [0.5, 1.0]`**。
   - 单眼可见源尺寸 `view_size()`（`:65-67`）会自动把 `source_size.x` 乘 `0.5`：输出 `5120×2560` 时，单眼 `view_size()` 自动是 `2560×2560`（**1:1 正方形**，正好匹配 180°×180° 经纬图）。
3. **单眼内部经纬映射**：`eye_uv()`（`:81-83`）对 `video_geometry == 1`：
   ```glsl
   u_eye = atan(d.x, -d.z) / PI + 0.5;            // 方位角：正前 -Z 为 0.5，正右 +X 为 0.75，正左 -X 为 0.25
   v_eye = 0.5 - asin(clamp(d.y, -1, 1)) / PI;    // 仰角：天顶 d.y=+1 为 0.0（上方），天底 d.y=-1 为 1.0
   ```

#### 14.5.2 反推：给定输出纹理像素 `(u, v)`，求镜头采样位置

为了让 `color_uv()` 采到的画面在眼球面上方位严格吻合，对输出纹理像素 `(u, v)`（`u ∈ [0,1]` 左→右，`v ∈ [0,1]` 对应 Godot 的 `per_eye_uv.y`）：

1. **拆分左右半**：
   - 左眼：`u < 0.5`，`u_eye = u * 2.0`（映射回 `[0,1]`）；
   - 右眼：`u >= 0.5`，`u_eye = (u - 0.5) * 2.0`；
   - 纵坐标 `v_eye = v`。
2. **按 `eye_uv` 逆变换求视线向量**：令经度 `lon`、纬度 `lat`：
   ```text
   lon = (u_eye - 0.5) * π      // u_eye=0.5（子图正中）→ lon=0（正前）；u_eye=0 → -π/2（正左）
   lat = (0.5 - v_eye) * π      // v_eye=0（子图顶）→ lat=+π/2（天顶）；v_eye=0.5 → lat=0（水平）
   ```
   在拼接器坐标系（**x 右、y 下、z 前**，与 `lens_project` 一致）下：
   ```text
   dir_eye = ( cos(lat)·sin(lon),  -sin(lat),  cos(lat)·cos(lon) )
   ```
   **互逆验证**：转回 Godot `d`（`d.x = dir.x, d.y = -dir.y, -d.z = dir.z`）后，`d = (cos(lat)sin(lon), sin(lat), -cos(lat)cos(lon))`。代回 `eye_uv`：`atan(d.x, -d.z)/π + 0.5 = lon/π + 0.5 = u_eye` ✓；`0.5 - asin(sin(lat))/π = 0.5 - lat/π = v_eye` ✓。**方位、高度与现有 VR180 shader 严丝合缝。**
3. **转到对应镜头局部坐标系**：`d_local = R_turn[eye] · dir_eye`（`R_turn` 由改装配置给出）。
4. **代入该镜头的内参多项式模型**得到归一化 UV `(s, t)`，乘画幅对齐系数 `area` 后采对应那张镜头纹理。**全程只有一只眼的矩阵与一只眼的内参，绝不跨镜头混合！**

#### 14.5.3 外参 `R_turn` 由安装欧拉角构造（不让用户手写 3×3 矩阵）

JSON 里给安装欧拉角（单位：**度**），由 C++ 构造安装姿态矩阵 `M_install`（把镜头局部轴变到单眼基准系 x右/y下/z前）：

```text
Rx(p) = [ 1     0       0    ]      Ry(y) = [ cos y  0  sin y ]      Rz(r) = [ cos r -sin r  0 ]
        [ 0   cos p -sin p ]              [  0     1    0    ]              [ sin r  cos r  0 ]
        [ 0   sin p  cos p ]              [-sin y  0  cos y ]              [  0      0     1 ]
M_install = Ry(yaw) · Rx(pitch) · Rz(roll)          （先 roll 自身横滚，再 pitch 俯仰，最后 yaw 水平朝向）
R_turn    = transpose(M_install)                   （投影用转置，把基准系视线转进镜头局部系）
```

**直观验证为什么取转置**：若左镜头物理向右偏了 `yaw = +10°`（内八往中间看），`M_install = Ry(10°)`，当用户正视正前方 `dir_eye = (0,0,1)` 时，视线落在镜头光轴的**左侧**。计算 `transpose(Ry(10°)) · (0,0,1) = (-sin 10°, 0, cos 10°)`，`x` 为负即镜头画面左侧——正确！

**初始推荐配置（两颗镜头正立朝前、光轴平行）**：
- 左眼：`yaw = 0, pitch = 0, roll = 0` → `R_turn_left = I`（正前方正好打在左镜头光心 `(cx, cy)`）。
- 右眼：同样 `0, 0, 0`（平行光轴 VR180，无穷远零视差，近处自然凸出屏幕，是业界标准且最舒服的做法）。
- 若某个 sensor 物理装倒了 180°：对应那只眼 `install_roll = 180`。

**两个全局微调参数（外参对齐神器）**：
- `convergence_deg`（汇聚微调，控制“零视差面”距离，范围 `[-15°, +15°]`，默认 `0`）：在构造时给左镜头 `install_yaw` 加 `+convergence_deg/2`、右镜头 `install_yaw` 加 `-convergence_deg/2`（对称内收/外张视线）。用于把零视差平面拉到主体距离（例如 2 米处），减少前景重影；正负方向实拍时按体感试调即可。
- `vertical_offset_deg`（右眼垂直视差微调，范围 `[-3°, +3°]`，默认 `0`）：只叠加在右眼的 `install_pitch` 上，专门消除两颗镜头机械安装的高低倾角差（垂直视差是 VR180 眼酸的最大元凶，这个参数能救命）。

#### 14.5.4 独立 GLSL 参考实现（可直接用于新增 `Vr180Renderer`）

**不复用现有 360° `Stitcher` 着色器的原因**：现有 `kPlace`/`kFragment` 绑定了 `part` 画幅缩放、`dim/haze` 曝光修正、`seam` 表与 `v.z` 半球选择。新写一个自包含的 `Vr180Renderer`（约 200 行 C++ EGLImage/Program 包装 + 下面这段 fragment shader）**不碰 360° 拼接代码一行**，风险完全隔离。单镜头投影没有跨镜头两次采样与曝光融合，直接**在片元着色器里逐像素算投影**即可，画质比顶点网格插值更锐利，顶点只需画一个全屏矩形。

```glsl
#version 300 es
#extension GL_OES_EGL_image_external_essl3 : require
precision highp float;
precision highp samplerExternalOES;

// 左、右镜头解码器输出的 AHardwareBuffer 零拷贝纹理（在 C++ 已按“物理左眼/右眼”绑定好纹理与参数）
uniform samplerExternalOES tex_left;
uniform samplerExternalOES tex_right;

// 归一化内参（由 C++ 按 lens_numbers 规则算好传入）：
//   focal  = vec2(fx / shown, fy / shown)
//   centre = vec2((cx - edge) / shown, (cy - edge) / shown)，其中 edge = (calibrated - shown) / 2
uniform vec2 focal_left;
uniform vec2 focal_right;
uniform vec2 centre_left;
uniform vec2 centre_right;
uniform vec4 k_left;        // k1..k4
uniform float k5_left;
uniform vec4 k_right;       // k1..k4
uniform float k5_right;
uniform vec2 tang_left;     // 切向畸变 b1, b2（即现有 lens bent[0], bent[1]，非 bent 模式为 0）
uniform vec2 tang_right;
uniform float area_left;    // 可见宽 / 解码 buffer 宽（处理 stride 对齐，通常 1.0）
uniform float area_right;

uniform mat3 turn_left;     // 左眼基准系 -> 左镜头局部系 的旋转（含安装欧拉角转置 + 汇聚微调）
uniform mat3 turn_right;

in vec2 frag_uv;            // 顶点着色器直接给 a_pos * 0.5 + 0.5（处理 flip 见下方说明）
out vec4 out_color;

// 与 insv_lens.h:67-78（angular=1）严格一致：
vec2 project_uv(vec3 v, vec2 focal, vec2 centre, vec4 k, float k5, vec2 tang, float area) {
    float across = length(v.xy);
    float to = atan(across, v.z) / max(across, 1e-6);   // 方向不变、模长 = 离轴角 θ（弧度）
    vec2 q = v.xy * to;
    float r2 = dot(q, q);                              // θ²
    float scale = 1.0 + r2 * (k.x + r2 * (k.y + r2 * (k.z + r2 * (k.w + r2 * k5))));
    q *= scale;                                        // DJI angular：弯曲角度本身
    float r2b = dot(q, q);
    vec2 p = q + vec2((r2b + 2.0 * q.x * q.x) * tang.x + 2.0 * q.x * q.y * tang.y,
                      (r2b + 2.0 * q.y * q.y) * tang.y + 2.0 * q.x * q.y * tang.x);
    return (centre + focal * p) * area;
}

void main() {
    bool is_left = frag_uv.x < 0.5;
    float u_eye = is_left ? frag_uv.x * 2.0 : (frag_uv.x - 0.5) * 2.0;
    float v_eye = frag_uv.y;

    float lon = (u_eye - 0.5) * 3.141592653589793;       // [-π/2, π/2]
    float lat = (0.5 - v_eye) * 3.141592653589793;       // [+π/2, -π/2]，v_eye=0 为天顶

    // x 右、y 下、z 前 的单位光线
    vec3 dir_eye = vec3(cos(lat) * sin(lon), -sin(lat), cos(lat) * cos(lon));

    if (is_left) {
        vec3 d = turn_left * dir_eye;
        vec2 uv = project_uv(d, focal_left, centre_left, k_left, k5_left, tang_left, area_left);
        if (d.z <= 0.0 || uv.x < 0.0 || uv.x > area_left || uv.y < 0.0 || uv.y > 1.0) {
            out_color = vec4(0.0, 0.0, 0.0, 1.0);
            return;
        }
        out_color = vec4(texture(tex_left, uv).rgb, 1.0);
    } else {
        vec3 d = turn_right * dir_eye;
        vec2 uv = project_uv(d, focal_right, centre_right, k_right, k5_right, tang_right, area_right);
        if (d.z <= 0.0 || uv.x < 0.0 || uv.x > area_right || uv.y < 0.0 || uv.y > 1.0) {
            out_color = vec4(0.0, 0.0, 0.0, 1.0);
            return;
        }
        out_color = vec4(texture(tex_right, uv).rgb, 1.0);
    }
}
```

**两个落地时必须注意的坐标细节**：

1. **垂直方向 `frag_uv.y` 与 `flip`**：  
   参考现有 `Stitcher`（`insv_gpu.h` `kVertex`）：当 `flip == false`（非 LAYER 输出到 MPV `target->fbo` 纹理）时，它在 `at.y = 0`（`latitude = +π/2` 天顶）处令 `gl_Position.y = -1`（即 OpenGL 纹理的 `v = 0` 行）。  
   因此，若你的 vertex shader 写 `gl_Position = vec4(a_pos, 0, 1); frag_uv = a_pos * 0.5 + 0.5;`（`a_pos.y = -1` 时 `frag_uv.y = 0`），则 `frag_uv.y = 0` 正好画在纹理 `v = 0` 行，而片元公式中 `v_eye = frag_uv.y = 0` 对应 `lat = +π/2` 天顶——**恰好与 Godot `color_uv` 的 `v_eye = 0` 为天顶一致**！  
   若走 LAYER 路径（`LayerCopy` 窗口 surface 有垂直翻转），则按现有 `Stitcher` 的约定给 `frag_uv.y` 乘一个 `u_flip` 开关（`frag_uv.y = u_flip ? 1.0 - v : v`）保持与 360° 路径一致。联调时用“抬头看画面内容应往下走”一眼即可验证正反。
2. **内参字段从现有 `Lens` 结构体取，不要重新猜 protobuf**：  
   `cx, cy, fx, fy` 和 `k1..k5`、`bent[0], bent[1]` 在 `parse_osv` 成功后已经保存在 `file.lens[i]` 里（`bent` 即 `rest[1..2]`）。`shown` 与 `calibrated` 也已在 `Recording` 中算好。C++ 直接复用 `lens_numbers` 算出的归一化数值传给 uniform 即可。

---

### 14.6 帧配对、接缝、稳像与曝光的取舍

| 子系统 | 原装 360° 行为 | 改装 VR180 策略 | 理由 |
| --- | --- | --- | --- |
| `SecondLens` 硬解与 `match(pts)` | `±1.5 ms` 配对、seek `hint`、超时回退 `stale`、网络饥饿暂停 | **100% 原样复用** | 左右眼帧时间对齐比 360° 更敏感，错位超过一帧就会有动态深度跳变 |
| `djmd` 姿态轨读取 | 进 `LiveAttitude` | 保持读取（开销极小） | 数据顺手读，后续需要统计或微幅防抖时可用 |
| `SeamWorker` / `SeamFinder` | 后台动态接缝表 + 曝光比 | **VR180 模式下不启动 `SeamWorker`，不调 `gl.look` / `seam.take`** | 跨镜头几何对齐对双目立体完全有害；关掉还省 CPU 和 PBO 带宽 |
| `view` 稳像矩阵 | `steadied ? live.view(file, pts) : Identity` | **VR180 强制 `Identity`**；且 `open` 返回 JSON 的 `can_steady` 对 VR180 返回 `false` | 180° 有限画幅经不起全向增稳旋转；让 `can_steady=false` 还能让现有 UI 的“增稳”开关自动隐藏，零额外 UI 代码 |
| 左右眼曝光差 | `SeamFinder` 在接缝平滑补偿 | 阶段一：拍摄端**锁定 M 档 ISO/快门与白平衡**；阶段二可选加一个全局单标量增益 `gain_right` | 不融缝时两颗镜头 Auto 曝光不一致会像“一只眼戴墨镜”。VR180 拍摄行业标准做法就是锁曝光与色温 |

---

### 14.7 外参标定怎么落地：三种固件情形与实操标定法

改装后 `djmd` 里参数分两部分看：
- **内参（`fx, fy, cx, cy, k1..k5`、切向 `bent`）**：镜头玻璃没换，基本仍然有效。
- **外参（`place` 四元数算出的安装矩阵）**：取决于改装后固件有没有重跑标定：

| 情形 | 样片表现 | 后果 | 处理办法 |
| --- | --- | --- | --- |
| **情形 A（最常见）** | `place` 仍是原厂背靠背数值，`between.m[8] <= -0.9`，槽位 `{17,3,1,11}` 正常 | `parse_osv` 能读出内参，但 `lens[1].turn` 是背靠背旋转 | **忽略文件算出的 `turn`**，用外部配置的 `R_turn` 覆写两颗镜头的 `turn`（内参照常使用） |
| **情形 B1** | 固件重标定后 `place` 变成同向，`m[8] > -0.9`，槽位仍能读到 | 在 `osv_format.h:162` 被误判拒绝 | VR180 模式下开启 `allow_parallel` 跳过 `m[8]` 背靠背硬限制；外参仍用外部 `turn`（也可开 `use_file_place: true` 直接用文件 `place` 再微调） |
| **情形 B2** | 固件重标定后连 `osv_lens` 所在槽位路径都变了，`{17,3,1,11}` 找不到 | 报 `calibration` 读取失败 | 给 `optional_slot_override` 指定具体 protobuf 路径（用附录 A 脚本直接查出来）；或实现特征搜索兜底（见下） |

**B2 特征搜索兜底（建议一起实现，代码不到 50 行）**：当指定槽位和默认 `{17,3,1,11}` 都找不到时，在标定块 protobuf 子树里递归遍历所有子 message，收集满足以下全部特征的 message：  
① 字段 `10` 与 `11` 都是相等的 varint 且在 `[256, 32768]`；② 字段 `1,2,3,4` 都是 wire 5 float 且 `fx,fy ∈ (side/8, side/2)`；③ `|cx - side/2|`、`|cy - side/2|` `< side/4`（VR180 放宽一点）。  
若恰好找到 ≥2 个不同实例，按 `slot_path` 指定或默认顺序给左、右镜头使用（并打 `QuestInsv` 日志打印选中的字段路径，便于核对）。

#### 14.7.1 第一步：先在电脑上跑脚本摸清样片底细（不改代码）

把**附录 A** 的 `inspect_osv.py` 存到电脑运行：

```bash
python inspect_osv.py CAM_XXXXXXXX.OSV
```

它会直接输出：
1. 容器里的所有轨道（`vide` / `soun` / `djmd`）、视频宽×高与编码 fourcc（确认是否还是 2 条方轨）；
2. 自适应挖出的所有 `osv_lens` 块的 **protobuf 路径 `path`**、`fx, fy, cx, cy, side, k1..k5`；
3. 每个块的 `place` 四元数与光轴方向向量，以及前两块的 `between.m[8]` 和光轴夹角（自动判定是情形 A 还是 B1）。

**怎么确认“视频流 0 是物理左眼还是物理右眼”？（不用写一行代码的妙招）**  
把样片复制一份，改名为 `lens_test.mp4`（**注意必须改掉末尾 `_D`**，避开 `InsvPreflight.renamed` 正则！）。在播放器里点它，它会作为普通 MP4 直接播放**视频轨 0** 的画面！你用手挡一下物理左边的镜头看画面黑不黑，立刻知道流 0 对应哪只眼。测完删掉这个改名副本即可。

#### 14.7.2 第二步：三步实拍视觉标定（确定外参欧拉角与交换开关）

准备一段样片：**三脚架固定改装相机**，对准有清晰**远处水平线/墙面水平砖缝**（距离 ≥ 10 米）加上 **1.5~3 米处的垂直物体（门框/立杆）** 的场景拍 10 秒。

1. **第 1 步：正立与左右归属**
   - 初值 `install_yaw/pitch/roll` 全 `0`，`swap_eyes = false`。
   - 若画面上下颠倒：对应那只眼 `install_roll` 改 `180`；横过来 90° 则改 `±90`。
   - **判断左右眼有没有反**：观察近处前景（如 1~2 米的立杆）。正常的 VR180 看近处物体应该是**往前凸出屏幕（正视差）**；如果感觉它是**往后凹陷进洞里**、或越看眼越胀，说明左右眼反了——把 `swap_eyes` 改成 `true` 立刻验证。
2. **第 2 步：对齐地平线（消除垂直视差，防眩晕的关键）**
   - 盯住 10 米外的水平砖缝/地平线，微调 `vertical_offset_deg`（或右眼的 `install_pitch`），每次 **0.05°~0.1°** 步进，直到左右眼看到的水平线**严格处于同一高度**。
   - 若垂直门框感觉两眼倾斜不一致：微调右眼的 `install_roll`（每次 0.05°），让竖边平行。
   - **强烈建议做一个实时滑条接口**（见 14.10 阶段 2）：在 `Vr180Renderer` 暴露 `set_turn(turn_left, turn_right)`，每次 `draw` 用最新矩阵。这样你在头显里戴着不用摘下来，直接拖菜单滑条看着地平线 1 分钟调平！
3. **第 3 步：调汇聚（舒适度与立体感强度）**
   - 平行光轴 `convergence=0` 时无穷远物体零视差、近处凸出。若你的拍摄主体总在 1.5~2 米近处且觉得太“浮出”，微调 `convergence_deg`（每次 ±0.1°~0.3°）把主体收进舒适深度范围。
   - 调好的数值通过设置页微调滑条保存到应用私有参数档案中，下次播放自动加载，无需用户手动建文件。
   - **额外福利**：本方案阶段一走眼缓冲纹理路径，播放器**原生自带的 `VR180 alignment` 菜单**（基于 `stereo_offset` 对左右眼整体 UV 微调）**可以直接用**，可作为微调补充。

#### 14.7.3 内部外参参数结构（存于应用私有存储，用户无需接触）

外参欧拉角、微调量等参数**不需要用户手动建 JSON 放到视频目录**。播放器在应用私有配置目录中保存一份“改装镜头组参数档案”（默认内置一套零角度初值，用户在设置页的微调滑条保存后写回私有配置；极个别标定槽位异常时才需要开发者改代码常量）。

内部序列化 JSON 结构（仅供代码读写，无需用户手工编辑）：

~~~json
{
  "version": 1,
  "output_width": 5120,
  "fov_deg": 180.0,
  "convergence_deg": 0.0,
  "vertical_offset_deg": 0.0,
  "use_file_place": false,
  "left":  { "install_yaw": 0.0, "install_pitch": 0.0, "install_roll": 0.0 },
  "right": { "install_yaw": 0.0, "install_pitch": 0.0, "install_roll": 0.0 }
}
~~~

说明：
- 文件是 `vr180` 还是 `vr360` **不由这个档案决定**，而是完全由 14.4.2 的“记忆优先、首次自动识别”决定。这个档案只负责提供 `vr180` 模式投影时用的外参矩阵与输出尺寸。
- 左右眼交换可复用 Godot 现有的 `swap_eyes` 设置项（在 VR180 模式下生效）或在原生档案中二选一维护，避免双重交换。

### 14.8 逐文件代码改动清单（精确到函数与落点）

所有改动都受 `vr180` 模式标志保护；`configJson` 为空且未开改装开关时走原有代码路径。

#### A. 原生 C++ 层（`native/mpv/insv/`）

1. **`osv_format.h` —— `parse_osv`（`:137`）参数扩展**：
   - 增加可选参数：`bool allow_parallel = false` 以及可选槽位路径覆盖（如 `const std::vector<int>& left_path = {}, const std::vector<int>& right_path = {}`）。
   - `allow_parallel == true` 时：
     - 跳过 `:162` 的 `between.m[8] > -0.9` 拒绝（`lens[1].turn` 仍按原公式算出，供 `use_file_place=true` 使用；VR180 默认随后会被外部 `R_turn` 覆盖）；
     - 槽位查找优先用非空 `left_path` / `right_path`，再试默认 `{17,3,1,11}`，再执行 14.7 的 B2 特征搜索；
     - 光心容差可适度放宽（如 `side/4`）；若字段 28（`place` 四元数）缺失但内参完整，`place` 置单位阵兜底（方便外部 `turn` 全权接管），非 VR180 模式保持严格校验不变。

2. **新增 `native/mpv/insv/vr180_gpu.h` —— `Vr180Renderer` 类**：
   - 接口设计：
     - `bool init()`：编译链接 14.5.4 节 shader（vertex shader 仅 4~6 顶点画全屏矩形并传 `frag_uv`），缓存全部 uniform location，创建左右两个 `GL_TEXTURE_EXTERNAL_OES` 纹理对象；
     - `void release()`：删除 GL program、texture 与缓存的 `EGLImage`（必须在 GL context 存活时调用）；
     - `bool draw(AHardwareBuffer* left_hw, int lw, int lh, AHardwareBuffer* right_hw, int rw, int rh, unsigned fbo, int out_w, int out_h, bool flip)`：
       - 复用 `Stitcher` 中 `AHardwareBuffer → eglGetNativeClientBufferANDROID → eglCreateImageKHR → glEGLImageTargetTexture2DOES` 的零拷贝绑定方式；
       - 绑定 `fbo`、`glViewport(0, 0, out_w, out_h)`、关闭 `GL_DEPTH_TEST` 与 `GL_BLEND`；
       - 设置 `focal/centre/k/tang/area` 与 `turn_left/turn_right` uniform，画全屏三角形带；
       - 末尾 `glFinish()` 并解绑纹理（与 `Stitcher` 一致，确保归还解码器前像素已读完）。

3. **`insv_film.h` / `insv_film.cpp` —— `Film` 与 `OpenFilm` 接入 VR180 分支**：
   - `Film` 接口新增 `virtual bool vr180() const { return false; }`（`OpenFilm` 覆盖返回 `mode == Vr180Stereo`）。
   - `open_film`（`:223`）：
     - 接收并解析 `config_json`；启用 VR180 时调 `parse_osv` 传 `allow_parallel = true` 和槽位覆盖参数；
     - 轨道检查沿用“必须有 2 条方形视频轨”（VR180 单颗镜头无意义，`pair` 单轨模式在 VR180 下不启用）；
     - 构造 `OpenFilm` 标记 `mode = Vr180Stereo`，按 JSON 计算 `R_turn`（含 `convergence_deg` 与 `vertical_offset_deg`），初始化 `Vr180Renderer`；
     - 返回 JSON 增加 `"vr180": true`，且对 VR180 把 `"can_steady"` 写为 `false`；`panorama_width` 仍为 `track_width * 2`。
   - `OpenFilm` 构造（`:95` 附近）：VR180 模式下**不启动 `SeamWorker`**，`seam` 指针留空。
   - **`draw` 中“物理眼 ↔ 流 ↔ 内参”的绑定规则（防踩坑核心！）**：
     定义清晰的不变量：**`lens[0]`（流 0 的内参）永远对应流 0 的解码帧 `first`；`lens[1]`（流 1 的内参）永远对应第二路帧 `other`**。  
     - 当 `swap_eyes == false`：左半画面用 `first`（流 0 帧）+ `lens[0]` 内参 + `left` 外参矩阵；右半画面用 `other`（流 1 帧）+ `lens[1]` 内参 + `right` 外参矩阵。
     - 当 `swap_eyes == true`（说明物理左眼实际是流 1）：左半画面用 **`other`（流 1 帧）+ `lens[1]` 内参 + `left` 外参矩阵**；右半画面用 **`first`（流 0 帧）+ `lens[0]` 内参 + `right` 外参矩阵**。  
     **关键点：交换的是“哪一路帧放在左/右半”，而每一路帧永远搭配它自己那一颗镜头的内参；外参 `left/right` 始终描述物理左/右眼的安装方向！** 按这个规则写 `draw` 永远不会出现“拿了左镜头的 `fx/cx` 去解右镜头画面的畸变”的错误。
   - `draw` 中 VR180 分支直接调 `vr180_renderer.draw(...)`，`view` 不乘 `live.view`（已在片元公式中由 `R_turn` 承担旋转）。

4. **JNI 与 `InsvNative.kt`**：
   - 在 `InsvNative` 的 `external fun open(...)` 参数末尾加 `configJson: String`（给 Kotlin 默认值 `= ""` 保持兼容现有测试调用，同时注意 JNI 底层 native 函数签名会多一个 `jstring` 参数——`InsvNative.kt` 的 `external` 声明和 C++ `Java_..._InsvNative_open` 的参数列表必须同步改，否则会抛 `UnsatisfiedLinkError`！建议把 C++ JNI 函数名对应的参数个数用 `javap` 或编译后检查确认一遍）。
   - C++ JNI 中把 `configJson` 转为 UTF-8 `std::string` 传入 `open_film`。

#### B. MPV 桥接层（`native/mpv/mpv_source.cpp`）

- 非 LAYER 路径 `insv_draw`（`:2384` 附近）**无需大改**：现有代码已取 `out_width = insv_width, out_height = insv_width/2`（2:1），把 MPV 第一路解码 `AHardwareBuffer` 与 `pts` 交给 `insv->draw(...)` 画到 `target->fbo`，并在 `:2594` 附近把上报 `ticket.width` 设为 `panorama_width`（`2:1` 比例）。
- VR180 输出的也是 2:1 纹理，完全落在这套尺寸契约内；Godot 端 `view_size()` 对 `HALF_EQUIRECT + stereo_sbs` 会自动把宽度折半得到正方形单眼画幅（14.5.1 已验证）。

#### C. Android Kotlin 层

1. **`InsvPreflight.kt`**：
   - 错误映射 `failure`（`:36`）保持不变（VR180 标定/轨道失败自然落到 `osv_unsupported`）。
   - `outputWidth`（`:98`）上限在 VR180 阶段一传 `layer = false` → 自动封顶 `maxEyeBufferWidth = 5120`（单眼 `2560`）。若私有参数档案里指定了 `output_width`，取 `minOf(intrinsicWidth, profileWidth)` 再交给 `outputWidth`。
2. **`MpvVideoBridge.kt`**：
   - `openInsv`（`:527`）内：接收打开参数透传下来的 `initialMode`（对应 14.4.2 A 的记忆模式）。非空则直接按该模式打开；为空（首次）则执行 14.4.2 B 的自动识别（必要时复用首帧 `AHardwareBuffer` 做重叠相似度判别），再把最终模式与私有参数档案里的外参一起编码为 `configJson` 传给 `InsvNative.open`。从返回 JSON 解析 `val vr180 = obj.optBoolean("vr180", false)` 保存到当前 film 状态对象上。
   - **阶段一强制非 LAYER**：在构造/读取 `layerRequested` 处加上 `&& !vr180`（参考 `:997` 附近），确保 VR180 走眼缓冲 Surface（尺寸 `insvWidth × insvWidth/2`，`:932` 公式无需改）。
   - **透传标志给 Godot**：在 `:2113` 和 `:2356` 两处构造 `source` JSON 的地方（现有 `source.put("insv", true)...`）各加 `.put("insv_vr180", film.vr180)`。

#### D. Godot GDScript 层

1. **`app/godot/scripts/mpv_video_display.gd`**：
   - **第 4360-4365 行**（merge `claimed` 处）：把 `"insv_vr180": claimed.get("insv_vr180", false)` 加入 merge 到 `media.format` 的键中。
   - **第 3887-3888 行**（强制 360° 默认布局处）：
     改为当 `bool(media.format.get("insv_vr180", false))` 为 true 时，若 `_layout_pending` 未显式指定 `geometry`，写入 VR180 默认布局（**先核对 `:1287` 附近 `stated` 字典读取的具体键名**：从 `:1287` 可见 `stereo_sbs` 取自 `stated.get("stereo", ...)`，因此设 `"geometry": Geometry.Geometry.HALF_EQUIRECT, "stereo": true` 即可让 `stereo_sbs` 默认成为 `true`，`top_bottom` 默认 `false`）：
     ```gdscript
     if bool(media.format.get("insv_vr180", false)):
         _layout_pending = {"geometry": Geometry.Geometry.HALF_EQUIRECT, "stereo": true}
     else:
         # 原有 EQUIRECT_360, stereo=false 逻辑保持原样
     ```
   - **LAYER 拦截保险**：在请求/检查 `supports_surface`（如 `:6313` 附近）或 `layerRequested` 决策处，若 `media.format.get("insv_vr180", false)` 为真强制走非 LAYER 路径。
   - `insta360_recording()`（`:6622`）仍因 `insv=true` 返回 true（自动禁用不兼容的 Alpha 抠图图层，合理，保留）。
2. **`app/godot/scripts/media_naming.gd`**：
   - `from_name`（`:45`）对 `.osv` 预设的初始值可以保守保持原样，因为真正布局在首帧渲染前才落定：原生 `open` 返回后 `media.format` 带上真实的 `insv_vr180`，由 `:3887` 在首帧出图前一次性设置正确的 `geometry` 与 `stereo_sbs`，不会先按错误布局闪一帧。
3. **`app/godot/scripts/video_layout_match.gd:79` 与 `media_facts.gd:145` / `media_info_page.gd:201`**：
   - `video_layout_match.gd:79` 中判断 `format.get("insv", false)` 的地方加上 `and not format.get("insv_vr180", false)`，避免把历史 360° 全景布局参数套到 VR180 上。
   - 分辨率详情显示处对 `insv_vr180` 显示单眼尺寸（`source_width / 2` × `source_height`，如 `2560×2560（单眼）`）。

---

### 14.9 上屏路径：阶段一（MVP）与阶段二（画质增强）

#### 阶段一（必做）：眼缓冲纹理路径

- 强制非 LAYER，GPU 画出 `W × W/2`（默认 `5120×2560`，单眼 `2560×2560`）SBS 半等距柱状纹理，由 Godot 用现成 `HALF_EQUIRECT` 半球网格 + `color_uv()` 渲染给左右眼。
- **优点**：
  1. 完全复用播放器已经成熟且经过验证的 VR180 渲染（`HALF_EQUIRECT`、`color_uv` 左右眼切分、`VR180 alignment` 微调菜单、远近/缩放调节），开发和联调难度最低；
  2. `2560×2560` 单眼纹理已高于 Quest 3（`2064×2208`）与 PICO 4（`2160×2160`）的单眼物理屏幕分辨率，清晰度足够。

#### 阶段二（可选增强）：LAYER 合成层双眼 Equirect2 直投

当需要突破眼缓冲 `5120` 上限、把单眼推到 `3840×3840` 原生清晰度时再做：
- 代码基础已具备：`native/xr-layer/video_layer.cpp:64` 支持 `XrCompositionLayerEquirect2KHR`（`video_layer.gd:260` 也支持 `HALF_EQUIRECT`），`video_layer.cpp:399` 注释说明 layer 结构体已含 `eye`（`0 both, 1 left, 2 right`）与 `sub`（`XrSwapchainSubImage` 像素裁剪矩形 `subImage`）字段！
- 做法：`LayerCopy` 照旧调 `InsvNative.draw` 把完整 SBS 帧画进 swapchain，但为左右眼各建一个 equirect layer（或按 XR 运行时双眼 equirect 能力配置），把左眼 layer 的 `sub` 设为左半像素矩形 `(0, 0, W/2, W/2)`、右眼 layer 的 `sub` 设为 `(W/2, 0, W/2, W/2)`，各自正确设置 `view`/`pose`（视线正前方，双目中心各自偏移 IPD/2 或按 layer 规范）。这样绕过 Godot 眼缓冲二次采样，清晰度最佳。阶段一跑通后再做此项即可。

---

### 14.10 开发阶段拆解与验收测试

#### 阶段 0：样片实测与左右流辨认（零代码改动）
- 录一段改装机 `.osv` 样片（≥10 秒，含远近参照物），拷到电脑跑附录 A 的 `inspect_osv.py`。
- 记录：视频轨数与尺寸、`djmd` 是否存在、`osv_lens` 数量与 `path`、`between.m[8]`（确定属情形 A / B1 / B2）。
- 把副本改名为 `lens_test.mp4` 在播放器普通播放，遮一颗镜头确认**流 0 是左还是右**，决定 `swap_eyes` 初值。

#### 阶段 1：最小可用 VR180 原型（眼缓冲路径）
实现 14.8 节 A + B + C + D 以及 14.4.2 的“记忆优先 + 首次自动识别”。先用几段改装样片和普通原装 360° 样片实测首次自动识别准确率与首帧判别阈值。

**验收清单（逐项打勾）**：
1. **基本形态**：头显中看到的是正前方的 VR180 立体世界，不是单目 360° 球，也不是正方形鱼眼；上下方向正确。
2. **真立体视差与左右眼归属**：看 1~2 米近处前景物体，感觉向前凸出（不是凹进去）；如有凹凸感反转，改 `swap_eyes` 立即恢复正常。
3. **垂直视差达标**：地平线/水平缝在左右眼中同一高度（用 `vertical_offset_deg` 调到 0.1° 内精度），连续观看 5 分钟无明显眼酸。
4. **边缘无异常黑弧/内参错位**：左右转动头部到 ±60°~80° 视野边缘，画面平滑过渡；若画幅内出现圆弧黑角，说明外参角度偏离过大或镜头实际有效视场小于设定 FOV，调小外参偏移或检查内参 `shown` 值。
5. **Seek / 暂停 / 倍速 / 循环**：连续 seek 20 次、暂停恢复 10 次，确认两眼画面始终同步跳转，无长时间一只眼卡旧帧。
6. **原装 360° 零回归**：
普通原装背靠背 `.osv` / `.insv` 首次打开自动识别必须判为 `vr360`，行为与改动前完全一致（360° 拼接、`EQUIRECT_360` 单目、接缝校正与增稳开关正常）；第二次打开命中记忆同样保持 `vr360`。
   - 现有单元测试 `InsvPreflightTest.kt` 与原生 `insv` host 测试全部通过（注意若给 `InsvNative.open` 加了默认参数，确认 `InsvPreflightTest` 等 mock/测试编译不受影响）。

#### 阶段 2：实时调参 UI 与配置固化（强烈推荐，大幅改善改装体验）
- 在设置/播放菜单加“改装 VR180 标定”面板：滑条实时调 `vertical_offset_deg`、`convergence_deg`、`left/right install_yaw/pitch/roll`（步长 `0.05°`）与 `swap_eyes` 开关。
- 原生侧只需 `Vr180Renderer` 每次 `draw` 读取一组原子更新的 `turn_left / turn_right`（`std::mutex` 保护的小矩阵即可），拖滑条时无需重新打开文件、不中断播放，戴头显 1 分钟即可把外参调准。
- 把调好的外参写入应用私有参数档案（或设置页微调滑条实时生效并自动保存）；按文件模式记忆 `mode_memory` 自动生效，用户下次打开该改装片直接按上次选择播放。

#### 阶段 3（可选）：LAYER 双眼直投与微幅共享防抖
- 按 14.9 阶段二打通 LAYER 双眼 `subImage` 合成层，提升清晰度到单眼 4K。
- 如确需手持电子防抖，只加**左右眼共享的同一个微幅旋转矩阵 `view`**（严格限制 yaw/pitch ≤ ±5°、roll ≤ ±10°），且绝不调用全向 `live.view`。

---

### 14.11 风险与对策

| 风险 | 后果 | 对策 |
| --- | --- | --- |
| 改装机只能录单视频流或录不出完整 MP4 索引 | 原生层打不开双轨 | 阶段 0 先用脚本验证。单流改装需先解决录制端；MP4 `moov` 未写完的断电文件需先修复索引 |
| 改装后内参 `cx/cy` 或焦距超出 `parse_osv` 校验容差 | 误报 `calibration` | VR180 `allow_parallel` 下放宽光心容差至 `side/4`；预留私有参数档案的内参覆盖字段 |
| 左右眼残余垂直视差 / 左右颠倒 | 眩晕或凹凸感反了 | 实时滑条（`vertical_offset_deg`）+ `swap_eyes` 开关；拍摄时固定相机姿态正立 |
| 两颗镜头自动曝光独立跳动 | 左右眼一亮一暗眼疲劳 | 拍摄端锁 M 档与固定白平衡（最有效）；后续可加全局单标量亮度补偿 |
| 内八角度过大（如 > 15°）导致特定距离梯形形变 | 近处墙面略显梯形，但垂直视差仍为零 | 平行投影下纯 yaw 不产生垂直视差，靠 `convergence_deg` 调整零视差面即可满足绝大多数改装；极特殊大内八再考虑加眼位偏移模型 |
| 极端首帧画面（如正对镜子、对称墙面）导致首次自动识别偶发误判 | 首次按了非预期的 VR180/360 模式打开 | 低方差/低置信度一律回退 `vr360`；误判时用户在菜单手动点一次 `180°` 或 `360°` 即可按新选择重开，并写入 `mode_memory` 永久纠正该文件后续播放 |

---

### 附录 A：改装 `.osv` 样片标定快速探查脚本（`inspect_osv.py`）

保存下面代码为 `inspect_osv.py`，在电脑上用 Python 3 运行（**只用标准库**，无需 FFmpeg / OpenCV，只读文件不修改）：

```bash
python inspect_osv.py CAM_XXXXXXXX.OSV
```

```python
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Inspect DJI .osv tracks and find osv_lens candidates inside the first djmd sample.
Pure Python 3 standard library, read-only. Works for case A / B1 / B2 diagnosis.
"""
import struct
import sys
import math


def iter_boxes(buf, start, end):
    pos = start
    while pos + 8 <= end:
        size, tag = struct.unpack_from(">I4s", buf, pos)
        hdr = 8
        if size == 1 and pos + 16 <= end:
            size = struct.unpack_from(">Q", buf, pos + 8)[0]
            hdr = 16
        elif size == 0:
            size = end - pos
        if size < hdr or pos + size > end:
            break
        yield tag, pos + hdr, pos + size
        pos += size


def find_child(buf, start, end, wanted):
    for tag, bs, be in iter_boxes(buf, start, end):
        if tag == wanted:
            return bs, be
    return None


def find_path(buf, tags, start, end):
    cur = (start, end)
    for t in tags:
        if not cur:
            return None
        cur = find_child(buf, cur[0], cur[1], t)
    return cur


def parse_tracks(buf):
    tracks = []
    moov = find_child(buf, 0, len(buf), b"moov")
    if not moov:
        return tracks
    for tag, bs, be in iter_boxes(buf, moov[0], moov[1]):
        if tag != b"trak":
            continue
        stbl = find_path(buf, [b"mdia", b"minf", b"stbl"], bs, be)
        if not stbl:
            continue
        handler = b""
        mdia = find_child(buf, bs, be, b"mdia")
        if mdia:
            h = find_child(buf, mdia[0], mdia[1], b"hdlr")
            if h and h[0] + 12 <= h[1]:
                handler = buf[h[0] + 8:h[0] + 12]
        fourcc, width, height = b"????", 0, 0
        stsd = find_child(buf, stbl[0], stbl[1], b"stsd")
        # SampleEntry header (size + format) is 16 bytes after stsd body start; data tracks are short
        if stsd and stsd[0] + 16 <= stsd[1]:
            entry_pos = stsd[0] + 8
            fourcc = buf[entry_pos + 4:entry_pos + 8]
            # VisualSampleEntry width/height are at +32/+34 relative to the entry start
            if fourcc in (b"avc1", b"hvc1", b"hev1", b"av01") and entry_pos + 36 <= stsd[1]:
                width, height = struct.unpack_from(">HH", buf, entry_pos + 32)
        first_size, count = 0, 0
        stsz = find_child(buf, stbl[0], stbl[1], b"stsz")
        if stsz and stsz[0] + 12 <= stsz[1]:
            fixed, count = struct.unpack_from(">II", buf, stsz[0] + 4)
            if fixed:
                first_size = fixed
            elif count > 0 and stsz[0] + 16 <= stsz[1]:
                first_size = struct.unpack_from(">I", buf, stsz[0] + 12)[0]
        offset = None
        stco = find_child(buf, stbl[0], stbl[1], b"stco")
        co64 = find_child(buf, stbl[0], stbl[1], b"co64")
        if stco and stco[0] + 12 <= stco[1]:
            offset = struct.unpack_from(">I", buf, stco[0] + 8)[0]
        elif co64 and co64[0] + 16 <= co64[1]:
            offset = struct.unpack_from(">Q", buf, co64[0] + 8)[0]
        tracks.append({
            "handler": handler, "fourcc": fourcc, "width": width, "height": height,
            "count": count, "first_size": first_size, "first_offset": offset,
        })
    return tracks


def read_varint(buf, pos):
    val, shift = 0, 0
    while pos < len(buf) and shift < 70:
        b = buf[pos]
        pos += 1
        val |= (b & 0x7F) << shift
        if not (b & 0x80):
            return val, pos
        shift += 7
    raise ValueError("bad varint")


def read_fields(buf):
    out = {}
    pos, n = 0, len(buf)
    while pos < n:
        key, pos = read_varint(buf, pos)
        fn, wt = key >> 3, key & 7
        if fn == 0 or fn > 536870911:
            raise ValueError("bad field")
        if wt == 0:
            v, pos = read_varint(buf, pos)
        elif wt == 1:
            if pos + 8 > n:
                raise ValueError("truncated")
            v = buf[pos:pos + 8]
            pos += 8
        elif wt == 2:
            ln, pos = read_varint(buf, pos)
            if pos + ln > n:
                raise ValueError("truncated")
            v = buf[pos:pos + ln]
            pos += ln
        elif wt == 5:
            if pos + 4 > n:
                raise ValueError("truncated")
            v = buf[pos:pos + 4]
            pos += 4
        else:
            raise ValueError("wire")
        out.setdefault(fn, []).append((wt, v))
    return out


def get_float(fields, num):
    for wt, v in reversed(fields.get(num, [])):
        if (wt == 5 or wt == 2) and len(v) == 4:
            return struct.unpack("<f", v)[0]
    return None


def get_int(fields, num):
    for wt, v in reversed(fields.get(num, [])):
        if wt == 0:
            return v
    return None


def get_floats(fields, num, count):
    for wt, v in reversed(fields.get(num, [])):
        if wt == 2 and len(v) == count * 4:
            return list(struct.unpack("<%df" % count, v))
    vals = [struct.unpack("<f", v)[0] for wt, v in fields.get(num, []) if wt == 5]
    return vals[:count] if len(vals) >= count else None


def quat_to_matrix(w, x, y, z):
    n = math.sqrt(w * w + x * x + y * y + z * z)
    w, x, y, z = w / n, x / n, y / n, z / n
    return [
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ]


def transpose(m):
    return [[m[j][i] for j in range(3)] for i in range(3)]


def matmul(a, b):
    return [[sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)] for i in range(3)]


def looks_like_osv_lens(fields):
    s10, s11 = get_int(fields, 10), get_int(fields, 11)
    if s10 is None or s11 != s10 or not (256 <= s10 <= 32768):
        return False
    fx, fy, cx, cy = (get_float(fields, k) for k in (1, 2, 3, 4))
    if None in (fx, fy, cx, cy):
        return False
    if not (s10 / 8.0 < fx < s10 / 2.0 and s10 / 8.0 < fy < s10 / 2.0):
        return False
    return abs(cx - s10 / 2.0) < s10 * 0.25 and abs(cy - s10 / 2.0) < s10 * 0.25


def scan_candidates(buf, prefix=(), depth=0, results=None, seen=None):
    if results is None:
        results = []
    if seen is None:
        seen = set()
    if depth > 14 or len(buf) > (1 << 20):
        return results
    try:
        fields = read_fields(buf)
    except Exception:
        return results
    if looks_like_osv_lens(fields):
        sig = (get_float(fields, 1), get_float(fields, 3), get_int(fields, 10))
        # Keep all distinct field paths even if values are identical (two lenses could share params)
        if prefix not in [r["path"] for r in results] and (sig, prefix) not in seen:
            seen.add((sig, prefix))
            q = get_floats(fields, 28, 4)
            place = None
            if q and 0.9 < math.sqrt(sum(v * v for v in q)) < 1.1:
                place = quat_to_matrix(*q)
            results.append({
                "path": list(prefix), "side": get_int(fields, 10),
                "fx": get_float(fields, 1), "fy": get_float(fields, 2),
                "cx": get_float(fields, 3), "cy": get_float(fields, 4),
                "k": [get_float(fields, k) for k in range(5, 9)] + [get_float(fields, 15) or 0.0],
                "q": q, "place": place,
            })
    for fn in sorted(fields.keys()):
        for wt, v in fields[fn]:
            if wt == 2 and len(v) >= 2:
                if all(32 <= b < 127 for b in v):
                    continue
                scan_candidates(v, prefix + (fn,), depth + 1, results, seen)
    return results


def read_moov(f):
    f.seek(0, 2)
    fsize = f.tell()
    pos = 0
    while pos + 8 <= fsize:
        f.seek(pos)
        hdr = f.read(16)
        if len(hdr) < 8:
            break
        sz, tag = struct.unpack(">I4s", hdr[:8])
        hlen = 8
        if sz == 1 and len(hdr) >= 16:
            sz = struct.unpack(">Q", hdr[8:16])[0]
            hlen = 16
        if sz == 0:
            sz = fsize - pos
        if tag == b"moov":
            f.seek(pos)
            return f.read(min(sz, 256 * 1024 * 1024))
        if sz < hlen:
            break
        pos += sz
    return None


def main():
    if len(sys.argv) < 2:
        print("Usage: python inspect_osv.py <file.OSV>")
        sys.exit(1)
    path = sys.argv[1]
    with open(path, "rb") as f:
        moov = read_moov(f)
        if not moov:
            print("ERROR: moov box not found (unfinished recording?).")
            sys.exit(1)
        tracks = parse_tracks(moov)
        print("=== Tracks (in MP4 moov order; video track order matches film open order) ===")
        vid_idx = 0
        data_tracks = []
        for i, t in enumerate(tracks):
            tag = ""
            if t["fourcc"] in (b"avc1", b"hvc1", b"hev1"):
                tag = "  <-- video stream %d" % vid_idx
                vid_idx += 1
            print("[%d] handler=%s fourcc=%s size=%dx%d samples=%d first_off=%s first_bytes=%d%s" % (
                i, t["handler"].decode("latin1"), t["fourcc"].decode("latin1"),
                t["width"], t["height"], t["count"], t["first_offset"], t["first_size"], tag))
            if t["fourcc"] == b"djmd":
                data_tracks.append(t)

        cands = []
        for dt in data_tracks:
            off, sz = dt["first_offset"], dt["first_size"]
            if off is None or sz <= 0:
                continue
            f.seek(off)
            payload = f.read(min(sz, 1024 * 1024))
            print("\n=== Scanning first djmd sample (offset=%d, bytes=%d) ===" % (off, len(payload)))
            cands = scan_candidates(payload)
            if cands:
                break

    if not cands:
        print("No osv_lens candidates found via field-10/11 heuristic. (Unusual firmware layout)")
        return

    print("Found %d candidate calibration block(s):" % len(cands))
    for idx, c in enumerate(cands):
        print("\n#%d path=%s side=%d" % (idx, c["path"], c["side"]))
        print("  fx=%.2f fy=%.2f cx=%.2f cy=%.2f" % (c["fx"], c["fy"], c["cx"], c["cy"]))
        print("  k1..k5 = %s" % [round(k, 6) if k is not None else None for k in c["k"]])
        if c["place"] is not None:
            print("  place quat (w,x,y,z) = (%.5f, %.5f, %.5f, %.5f)" % tuple(c["q"]))
            p = c["place"]
            print("  optical axis (+z of lens in calib frame) = (%.3f, %.3f, %.3f)" % (p[0][2], p[1][2], p[2][2]))
        else:
            print("  field 28 (place) missing or non-unit quaternion")

    mated = [c for c in cands if c["place"] is not None]
    print("\n=== Verdict ===")
    if len(mated) >= 2:
        r0, r1 = mated[0]["place"], mated[1]["place"]
        between = matmul(r1, transpose(r0))
        m8 = between[2][2]
        z0 = (r0[0][2], r0[1][2], r0[2][2])
        z1 = (r1[0][2], r1[1][2], r1[2][2])
        cosang = max(-1.0, min(1.0, sum(z0[i] * z1[i] for i in range(3))))
        print("First two blocks: between.m[8] = %.4f, optical axis angle = %.2f deg" % (m8, math.degrees(math.acos(cosang))))
        if m8 <= -0.9:
            print("Case A: Back-to-back place still in djmd. Default parse_osv passes calibration,")
            print("        but you MUST override lens[i].turn with external VR180 rotation matrices.")
        else:
            print("Case B1: place is NOT back-to-back -> stock parse_osv REJECTS at osv_format.h:162!")
            print("         Must enable allow_parallel in VR180 mode and supply external turn matrices.")
    else:
        print("Intrinsics found but place quaternions missing: relax place check under allow_parallel.")
    print("\nTip: copy file to 'lens_test.mp4' (without _D) and play normally to see video stream 0;")
    print("cover your physical left lens with your hand to know which stream belongs to which eye.")


if __name__ == "__main__":
    main()
```

**脚本使用提示**：
- 如果你的改装固件把第一个 `djmd` sample 写得很大（例如包含多帧缓存），脚本上限只取前 `1 MiB`（与 C++ `insv_film.cpp` 读取上限一致）。
- 如果默认字段路径不同导致 `path` 不是 `[2,6,...]` 而是其他数组，把脚本打印出的 `path` 数组填进代码常量或私有参数档案的 `optional_slot_override` 中即可指定选用哪两个标定块（普通用户自动识别内参流程不依赖手动填此项）。
