# MR 调光（Adjust Dimming）按钮绘制与事件监听原理

> 代码基线：main @ 9155abe5（合并 upstream 0.20.11 后）。所有行号基于 `app/godot/scripts/ray_menu.gd`，除非另行标注。

## 1. 代码位置总览

| 位置 | 职责 |
|---|---|
| `ray_menu.gd:55-68` | 常量与状态变量 |
| `ray_menu.gd:1311-1318` | footer 按钮行构建（按钮本体 + rail 挂载点） |
| `ray_menu.gd:784-855` | dimming rail 全套：同步 / 绘制 / 刷新 / 落点换算 / 结束拖拽 |
| `ray_menu.gd:934-963` | `_button()` 通用按钮绘制 |
| `ray_menu.gd:1137-1145` | `_round()` 圆形按钮（footer 图标按钮基础） |
| `ray_menu.gd:1366-1373` | `_footer_button()` footer 专用按钮包装 |
| `ray_menu.gd:1682-1717` | `_update_highlights()` hover 高亮 |
| `main.gd:10979-10980` | 信号接线：`dimming_preview` / `dimming_commit` |
| `main.gd:12225` / `12248` | 数据层 `_passthrough_level()` / 提交持久化 |
| `xr_display.gd:262` | gamma 2.2 映射 `_passthrough_blackness` |

## 2. 常量与状态

### 2.1 按钮 target 常量

```gdscript
const ADJUST_DIMMING := -1026        # footer 上的调光按钮本体
const ADJUST_DIMMING_RAIL := -1027   # 展开后的滑条（rail）命中按钮
const DIMMING_RAIL_SIZE := ...       # rail 尺寸常量
```

target 是按钮在 `_buttons` 字典数组里的身份标识，事件路由、hover 集合、tooltip 都以它为准。

### 2.2 dimming 状态变量（`ray_menu.gd:55-68`）

| 变量 | 用途 |
|---|---|
| `_dimming_open` | rail 当前是否展开 |
| `_dimming_hover_since` | hover 在按钮上的起始时刻，做 dwell 自动展开 |
| `_dimming_grace_since` | 离开 rail 后的宽限起始时刻，做自动收起 |
| `_dimming_hand` | 正在拖拽的手柄（同时只有一手能拖） |
| `_dimming_preview` | 拖拽中的当前预览值（0~1，1% 吸附） |
| `_dimming_knob` / `_dimming_fill` / `_dimming_label` | rail 的旋钮 / 填充条 / 百分比标签节点引用 |

## 3. 绘制原理

### 3.1 footer 按钮行

每次会话控件刷新（`refresh_session_controls` → footer 布局函数）都会重建 footer 按钮行。调光按钮固定在 **passthrough 开关左侧一个槽位**（`ray_menu.gd:1299`）：

```gdscript
# ray_menu.gd:1314-1315
_footer_button(ADJUST_DIMMING, "adjust_dimming",
    Vector2(centre.x - FOOTER_DIAMETER - FOOTER_GAP, _footer_centre.y),
    float(state.get("passthrough_level", 1.0)) < 1.0 and dimming_enabled,
    dimming_enabled, dimming_tip)
```

- `active`（第 4 参）：当前调光值 < 100% 时按钮带"激活"底点；
- `enabled`（第 5 参）：透视开启、头显支持且非 alpha 合成模式时才可点（`ray_menu.gd:1308-1310`）；
- `dimming_tip`：`ray_menu.gd:1311-1313`，可用时是 I18n 文案 "Adjust dimming"（`zh.json:320` "调整调光"），不可用时提示不可用原因。

### 3.2 单个按钮的三层构建

`_footer_button` → `_round` → `_button`，每层只做一件事：

**`_button(target, text, centre, size, enabled, icon, primary, parent)`（`ray_menu.gd:934-963`）**

1. `_quad(size, z=0.002, 底色, ...)` 建一个 QuadMesh 面片当按钮底板；
2. `_style_face(node, Finish.BUTTON)` 挂 UI shader 材质，写入 `corner_radius = minf(0.022, size.y * 0.31)` 做圆角；
3. 有文本加 Label3D（`text` 为空则跳过）；有图标调 `_icon()` 从图标 atlas 采样（`Icons.Providers` 决定着色与缩放）；
4. 登记进 `_buttons`：`{"target", "rect": Rect2(centre - size/2, size), "enabled", "node", "base_color", "foreground"}`——**这张表就是后面射线命中检测和高亮的数据源**；
5. 若有文本，`_grow_captions.call_deferred()` 延迟把标签放大到不越界为止。

**`_round(target, icon, centre, diameter, ...)`（`ray_menu.gd:1137-1145`）**

调 `_button`（text 传空、icon 居中、尺寸 = 直径），再把样式换成 `Finish.FLOATING`（悬浮圆形），`corner_radius = diameter * 0.5` 全圆角；tooltip 写入 `_tips[target]`。

**`_footer_button(target, icon, centre, active, enabled, tip)`（`ray_menu.gd:1366-1373`）**

在 `_round` 之上做三件 footer 专属的事：

1. **扩大命中域**：`button.rect` 改写成以 `FOOTER_HIT_SIZE` 为边长的正方形（视觉圆直径小于指尖命中域，方便射线点中）；
2. `hover_disabled = true`（footer 按钮用自定义 hover 反馈而非默认变色）、`tip_below = true`（tooltip 显示在按钮下方）；
3. `active` 时在按钮底部加一个 1.4cm 标记点，表示"当前已调暗"。

### 3.3 dimming rail：展开时动态创建

点击按钮后，同一布局函数里挂 rail（`ray_menu.gd:1316-1318`）：

```gdscript
if _dimming_open and dimming_enabled:
    _draw_dimming_rail(Vector2(centre.x - FOOTER_DIAMETER - FOOTER_GAP, _footer_centre.y))
```

`_draw_dimming_rail(anchor)`（`ray_menu.gd:808-831`）的结构设计要点是 **"host 按钮 + 子节点"**：

1. **host 透明按钮**：先建一个看不见的面片按钮，target = `ADJUST_DIMMING_RAIL`、`enabled = false`、`hover_disabled = true`——它只负责接收射线命中，不参与高亮；
2. **面板 `_panel(88, ...)`**：rail 的背景卡片；
3. **轨道 / 填充 / 旋钮 / 百分比标签**全部作为 host 按钮的**子节点**挂上去。

这样设计的原因：释放时 `free_children()` 从按钮节点级联删除，host 按钮连同整条 rail 一次清干净，无需单独记账；重绘 rail 时也只动子节点。

**局部重绘**：拖拽中数值变化不重建整条 rail，只调 `_refresh_dimming_rail()`（`ray_menu.gd:832-842`）——重设填充条长度、旋钮位置、标签文字（百分比取整 + % 符号）。

## 4. hover 事件监听

### 4.1 每帧射线命中

两手柄每帧都走 `update_pointer`（`ray_menu.gd:558-600` 一带）：

1. 手柄射线 `_pointer_ray(hand)` 发出；
2. `_nearest_hit(origin, direction)` 遍历 `_buttons`，对每个 `button.rect`（圆角矩形）做射线求交，返回最近命中的 target；
3. 写入 `_hover[hand] = target`（没命中则删该项）。

`_hover` 字典是**所有 hover 语义的单一事实来源**。

### 4.2 dwell 展开 / grace 收起

每帧 `_hover` 更新后调 `_sync_dimming_rail()`（`ray_menu.gd:784-806`）：

- **hover 落在 ADJUST_DIMMING 上**：记录 `_dimming_hover_since`；持续 `PASSTHROUGH_DWELL_MS`（约 450ms）后自动置 `_dimming_open = true` 并刷新会话控件——rail 展开（等效于点击）；
- **hover 落在 ADJUST_DIMMING_RAIL 上**：清 dwell 计时；手离开 rail 后开始 grace 计时，超过宽限期自动收起；
- **其余情况**：清 dwell 计时（不立即关 rail，给移向 rail 的过程留时间）。

### 4.3 视觉与 tooltip 反馈

`_update_highlights()`（`ray_menu.gd:1682-1717`）每次 `_hover` 变化后运行：

- 取 `_hover.values()` 为 hovered 集合；
- 普通按钮：`surface_color` 换成 hover 色（主色按钮用 `primary_hover`，其余 `hover`），图标/文字墨色随填充联动（`_light_inks`）；
- footer 按钮因 `hover_disabled = true` 不走变色，但 tooltip 照常：`_update_tooltip()` 根据 `_hover` 与 `_tips` 显示/隐藏 "Adjust dimming"。

## 5. 点击与拖拽

### 5.1 按下

手柄触发 `press_pointer(hand, origin, direction)`（`ray_menu.gd:669-697` 一带）：

1. 先看捕获状态：dimming 拖拽中（`footer_captured` 由 `_dimming_hand != null` 等构成）时 footer 主按钮让位，不响应；
2. `ray_hit(...)` 求命中 target；
3. 命中 `ADJUST_DIMMING` → `_activate_hit` → `_activate_footer(ADJUST_DIMMING)`：翻转 `_dimming_open`，刷新会话控件（rail 出现/消失）；
4. 命中 `ADJUST_DIMMING_RAIL`（rail 已展开时）→ 记录 `_dimming_hand = hand`，立即 `_set_dimming_at(...)` 进入拖拽，并 `accept_event` 阻断下层。

### 5.2 拖拽

拖拽期间该手柄的 `update_pointer` 走独占分支：`_dimming_hand == hand` 时直接

```gdscript
# ray_menu.gd:844-850
func _set_dimming_at(y: float) -> void:
    var point := project_pointer(...)          # 世界射线 → 菜单本地平面（z=0）
    var level := clampf(1.0 - inverse_lerp(bottom, top, point.y), 0.0, 1.0)
    level = snappedf(level, 0.01)              # 1% 吸附
    if not is_equal_approx(level, _dimming_preview):
        _dimming_preview = level
        _refresh_dimming_rail()                # 只重绘 rail 子节点
        dimming_preview.emit(_dimming_preview) # 广播预览（不落盘）
```

`project_pointer`（`ray_menu.gd:294-301`）把世界射线投到菜单局部 z=0 平面再转本地坐标，rail 取 `.y` 做线性换算。

### 5.3 松开 / 提交 / 清理

- 手柄松开 → `_release_footer(...)` → `_finish_dimming_drag()`（`ray_menu.gd:851-855`）：预览值有变化才 `dimming_commit.emit(_dimming_preview)`，随后清 `_dimming_hand`、`_dimming_preview`；
- 另一手按下会取消当前拖拽（先 `_finish_dimming_drag()` 提交掉已有预览）；手柄追踪丢失调 `cancel_pointer` 清理 `_dimming_hand`；菜单关闭/重布局时 `free_children()` 级联清掉 rail 全部节点。

## 6. 数据流（点到调光生效）

```
手柄射线
  └─ ray_menu.gd  press / drag / release
        ├─ dimming_preview.emit(level)  → main.gd:10979 _preview_passthrough_level()
        │                                    └─ 广播 display.preview_passthrough_level（实时预览）
        └─ dimming_commit.emit(level)   → main.gd:10980 _commit_passthrough_level()
                                             ├─ 写回 app_state["passthrough_level"]（持久化）
                                             └─ display.set_passthrough_level(level)
                                                   └─ xr_display.gd:262  blackness = 1 - pow(level, 2.2)
                                                         ├─ FB 相机层滤镜：texture_opacity_factor = pow(level, 2.2)
                                                         └─ 眼缓冲黑罩：ALPHA = pow(level, 2.2)
```

## 7. 关键时序小结

1. **hover**：`update_pointer`（每帧/每手）→ `_nearest_hit` → `_hover[hand]` → `_sync_dimming_rail`（dwell 450ms 展开 / grace 自动收起）+ `_update_highlights`（变色 / tooltip）；
2. **点击**：`press_pointer` → `ray_hit` → 命中按钮翻转 `_dimming_open` 重建 footer（rail 作为子树出现）；
3. **拖拽**：rail 命中设 `_dimming_hand`，该手后续帧直接 `_set_dimming_at`（1% 吸附，只发预览）；
4. **提交**：松手 `_finish_dimming_drag` 发 `dimming_commit` → main.gd 落盘并下发 xr_display.gd，gamma 2.2 映射后作用到 FB 滤镜或眼缓冲罩。

## 8. 维护提示

- 调光按钮的**可用性**由 `_footer_button` 调用处的 `dimming_enabled`（on + supported + 非 alpha 合成）控制，改准入条件只动 `ray_menu.gd:1308-1310`；
- rail 的任何新子节点必须挂到 host 按钮（`ADJUST_DIMMING_RAIL` 的 node）下，才能随 `free_children()` 正确释放；
- 预览与提交分离是刻意的：拖动中只发 `dimming_preview`，松手才 `dimming_commit` 落盘，避免配置被中间值刷写；
- 手感相关参数集中在文件顶部常量区（dwell/grace 毫秒数、rail 尺寸、吸附步长 0.01）。

## 9. 附：项目场景结构与节点层次

### 9.1 场景清单

| 场景 | 根节点 | 脚本 | 说明 |
|---|---|---|---|
| `scenes/launch.tscn` | Launch (Node3D) | `launch.gd` | 当前主入口（0.20.11 起），启动画面（logo + 忙碌环），就绪后挂接主场景 |
| `scenes/main.tscn` | VRPassthroughPlayer (Node3D) | `main.gd` | 主播放器场景，单节点占位；全部 UI 由 main.gd 动态构建 |
| `scenes/cinema_desktop_player.tscn` | CinemaDesktopPlayer (Node3D) | `environments/cinema_desktop_player.gd` | 影院桌面播放器环境 |
| `scenes/cinema_prototype.tscn` | GrandCinemaPrototype (Node3D) | `environments/cinema_prototype.gd` | 大影院原型环境 |
| `environments/christmas_cabin/room.tscn` | 房间环境（11 个节点） | — | 圣诞小屋环境 |
| `addons/xr-simulator/XRSimulator.tscn` | XRSimulator (Node) | — | XR 模拟器插件（桌面无头显调试） |
| `tests/test_cinema_build_gate.tscn`、`tests/test_second_ui_build_gate.tscn` | — | — | 构建门禁测试场景 |

### 9.2 启动链路：launch → main

`project.godot` 的 `run/main_scene` 为 `res://scenes/launch.tscn`（0.20.11 起，此前是 `main.tscn`）。

`launch.gd` 流程：

1. **极简预加载**：只预加载 7 个核心脚本（`launch.gd:6-13`：MainLogo、BusyRing、Display、Quality、QiyuController、LayerProviders、PlatformMethods）。文件头注释明确：每个 preload 都会推迟首画面，列表必须短；
2. **构建启动画面**：`world`（`launch.gd:39`）→ `origin`（XROrigin3D，`launch.gd:43`）→ `camera`（XRCamera3D，`launch.gd:45`），以及 `board` 承载 MainLogo 启动图（`launch.gd:48-49`）；
3. **挂接主场景**：就绪后 `tree.root.add_child(player)`（`launch.gd:92`）直接挂 main.tscn 实例。不用 `change_scene_to_packed`——注释（`launch.gd:88`）说明切场景的瞬间头显会保持看到空画面，直接 add_child 让最后一帧持续显示。

### 9.3 main.tscn 运行时节点层次（main.gd 动态构建）

main.tscn 本身是空壳（单节点 + 脚本）。运行时由 main.gd 逐步构建：

```
VRPassthroughPlayer (Node3D, main.gd)
├── 核心显示
│   └── display            # XrDisplay：透视层 / 眼缓冲罩 / FB 滤镜 / gamma 调光映射
├── 菜单系统
│   ├── vr_passthrough_menu  # VR 透视面板（0.20.11 起仅 exit，dimming 已迁到全局 footer）
│   ├── recent_menu          # _create_library_menu()：媒体库菜单，内含 web_browser
│   ├── player_menu          # _create_player_menu()：播放控制菜单
│   ├── photo_menu           # PhotoHost
│   └── music_menu           # MusicMenu（audio = background_audio）
├── 内容显示
│   ├── photo                # PhotoDisplay
│   └── video                # 弹幕关联 player_menu
├── 射线交互
│   └── ray_menu 体系        # RayMenuScript：全局 footer、Adjust Dimming 按钮、射线命中与事件路由
└── web 浏览器（挂在 recent_menu 下）
    └── web_browser          # WebBrowserPage / WebBrowserBend：清晰度 / 降噪 / 色彩配置
```

主要创建点：`vr_passthrough_menu`（`main.gd:720`）、`photo`（`main.gd:730`）、`recent_menu = _create_library_menu()`（`main.gd:764`，工厂函数在 `main.gd:461`）、`player_menu = _create_player_menu()`（`main.gd:882`，工厂函数在 `main.gd:464`）、`photo_menu`（`main.gd:921`）、`music_menu`（`main.gd:942`）。

### 9.4 架构要点

- 本项目（0.20.11 基线）是**"单场景 + 代码构建 UI"**架构：4 个业务 .tscn 全部是单节点脚本壳，节点树几乎 100% 由脚本动态创建/销毁（ray_menu 的 `free_children()` 级联释放、main.gd 的 `_create_*` 工厂方法）。这解释了为什么 git 合并冲突集中在 .gd 脚本而非 .tscn 场景文件；
- 调光按钮所在的全局 footer 由 ray_menu.gd 的 `place_session_controls` 布局构建，挂在菜单节点下，与 main.tscn 没有静态父子关系——它就是 `ray_menu.gd:1311-1318` 每次会话控件刷新时重建的那棵子树；
- launch.tscn 与 main.tscn 之间也没有静态实例化关系：launch.gd 运行时 `instantiate()` main.tscn 再挂到 root（`launch.gd:85-92`）。

## 10. 附：XrDisplay 内容与视频幕布（球面 / VR180）

### 10.1 display 是什么

main.gd 里的 `display` 是 `XrDisplay`（`scripts/xr_display.gd`）实例——**不是一块幕布，而是 XR 显示管理器**，统筹会话、背景、调光、合成层与性能五大子系统：

```
XrDisplay (xr_display.gd)
├── XR 会话
│   ├── configure() / _initialize_xr() / _join_session()     # 启动与状态事件
│   ├── REFERENCE_SPACE_FALLBACK = [2, 3, 1, 0]              # STAGE → LOCAL_FLOOR → LOCAL → VIEW
│   └── head_tracking_mode()                                 # 3DoF/6DoF 判定（startup_logo 等待用）
├── 背景球 backdrop（R = 900，跟随眼睛）
│   └── set_scenery(sky, yaw, spatial_material, color)       # 场景天空 / panorama / 纯色
├── 调光黑罩 dim_backdrop（与 backdrop 共享球 mesh）
│   ├── _passthrough_blackness()  gamma 2.2 映射（本文第 6 节）
│   └── _apply_passthrough_dim()  FB 相机层滤镜路径
├── 合成层开关
│   └── video_layer / menu_layers / browser_layer / pc_layer / book_layers
└── 性能系统
    ├── dynamic_resolution（SCALE_STEPS 四档 1.0→0.7）
    ├── CLIMB 性能等级爬升（Pico 专属，CLIMB_LEVELS 三档）
    ├── foveation / MSAA / scene_relief（SCENE_RELIEF_FOVEATION）
    └── 刷新率选择（menu / video / interpolation 三种策略）
```

### 10.2 两个球

项目里有两个球面，容易混淆：

| | 背景球 backdrop | 视频幕布 media_surface |
|---|---|---|
| 文件 | `xr_display.gd:49-62` | `media_surface.gd:67` |
| 半径 | `BACKDROP_RADIUS = 900.0` | `SPHERE_RADIUS = 50.0` |
| 材质 | `layer_backdrop.gdshader` | 按投影模式换 mesh |
| 用途 | 显示场景天空 / panorama / 兜底底色 | 贴视频画面 |
| 调光 | `dim_backdrop` 共享同一 mesh（黑罩） | 不参与调光 |

侧视剖面（VR180 播放时）：

```
                 backdrop 球 R = 900（世界空间，包眼，场景天空）
              ┌──────────────────────────────────────────┐
            ╱   dim_backdrop 黑罩（共享球面，先画，可调光）  ╱
           │  ┌────────────────────────────────────────┐  │
           │ ╱   VR180 前半球幕布 R = 50（画面贴内壁）   ╲ │
           ││        ╭──────────────╮                   ││
           ││      ╱    画面区域     ╲                  ││
           ││     │    ⚈ 眼（球心）   │    ← 后半球为空  ││
           ││      ╲                ╱                   ││
           │ │       ╲────────────╱                     │ │
           │  └────────────────────────────────────────┘  │
            ╲                                            ╱
              └──────────────────────────────────────────┘
```

要点：

- **backdrop 挂在 XR camera 下**（`attach_backdrop(parent)`，`xr_display.gd:49`），球心永远与眼睛重合，视觉上"世界随头转"；
- `set_backdrop_last()`（`xr_display.gd:80-84`）把排序压到最后：GLES3 按物体中心估深度，球心在眼处会被排到最前导致每像素都跑天空 shader；压到最后后，被场景覆盖处的片元被深度测试丢弃，行为等同引擎自带 Sky（注释里有 perf_tune 调试开关说明）；
- **dim_backdrop 共享同一个 SphereMesh 实例**，`sorting_offset = 1.0e7` 让它在 transparent pass 最先画——注释（`xr_display.gd:64-66`）："Black veil over the real-world camera ... draws first in the transparent pass so transparent video quads and UI blend over it untouched"。即黑罩先垫底，透明视频 quad 和 UI 不受影响地叠加。

### 10.3 视频幕布的四种投影几何

`video_geometry.gd:3`：

```gdscript
enum Geometry { FLAT, HALF_EQUIRECT, FISHEYE, EQUIRECT_360 }
```

| geometry | mesh 构建（`media_surface.gd:121-126`） | 形态 |
|---|---|---|
| `FLAT` | 平面 quad | 普通屏幕，射线用 `screen_hit()` |
| `HALF_EQUIRECT`（VR180） | `Geometry.hemisphere(SPHERE_RADIUS, 144, 72, TAU)` | 前半球内壁 |
| `FISHEYE` | hemisphere + FOV 限制（`set_fisheye_fov`） | 鱼眼碗 |
| `EQUIRECT_360` | `Geometry.hemisphere(SPHERE_RADIUS, 144, 72, TAU)` | 整球内壁 |

`video_geometry.gd:5` 注释说明半球跨度：经度 `[span]` 绕 -Z，`PI` 为 VR180、`TAU` 为 360°。

### 10.3.1 360 整球详解（EQUIRECT_360）

构造函数虽叫 `hemisphere()`，但**第四个参数是经度跨度**，取 `TAU`（360°）时生成的是完整球面内壁：

```gdscript
# media_surface.gd:117-121
elif geometry == Geometry.Geometry.EQUIRECT_360 or (geometry == Geometry.Geometry.FISHEYE and fisheye_fov > 180):
    # Lenses wider than 180 degrees reach behind the viewer: the whole sphere, black beyond the lens.
    if not _sphere:
        _sphere = Geometry.hemisphere(SPHERE_RADIUS, 144, 72, TAU)
    panel.mesh = _sphere
    _center_on_view()
```

要点：

- **整球覆盖**：R=50m、144×72 细分，画面贴全球内壁，身后也有画面——这正是它与 VR180 的本质区别（`main.gd:2848` 的 `z > 0` 命中丢弃只在 `HALF_EQUIRECT` 分支，360 无此过滤）；
- **分支合并**：FOV > 180° 的鱼眼与 EQUIRECT_360 共用同一个 `_sphere` mesh。注释说明原因：超过 180° 的镜头会绕到观看者身后，必须整球承载，镜头画面之外的区域由 shader 保持黑色；
- **缓存复用**：`_sphere` / `_hemisphere` 是两个分开缓存的 mesh 实例（`if not _xxx` 惰性创建），VR180 ↔ 360 切换时直接换 `panel.mesh`，不重建几何体。

VR180 与 360 剖面对比（眼在球心）：

```
   VR180                          360
                                · · · · · ·
      画面· · · ·              ·    画面    ·
        ·       ·              ·           ·
   空 →  ⚈       ← 空     画面 → ⚈ ← 画面（身后也有）
        ·       ·              ·           ·
      · · · · ·                ·    画面    ·
                                · · · · · ·
   前半有画面                   全球有画面
```

| | VR180（`HALF_EQUIRECT`） | 360（`EQUIRECT_360`） |
|---|---|---|
| mesh | `_hemisphere = hemisphere(R)`（span 默认 PI） | `_sphere = hemisphere(R, 144, 72, TAU)` |
| 覆盖 | 前 180° 半球 | 全球 360° |
| 身后 | 空（`main.gd:2848` 命中丢弃） | 有画面 |
| mesh 缓存 | `_hemisphere` | `_sphere`（FOV>180 鱼眼复用） |

### 10.4 VR180 播放形态详解

**幕布**：`media_surface.gd:121-126` 用 `Geometry.hemisphere()` 生成 R=50m、144×72 细分的半球，视频画面渲染在半球**内表面**，观看者位于球心。

**后半球为空**：射线命中检测在 `main.gd:2836-2853`——

```gdscript
# A 360 picture fills every direction; VR180 still has an empty rear half.
...
if surface.geometry == Geometry.Geometry.HALF_EQUIRECT and point.z > 0: return null
if surface.geometry == Geometry.Geometry.FISHEYE and acos(...) > deg_to_rad(surface.fisheye_fov) * 0.5: return null
```

注释（`main.gd:2836`）直说："360 图填满所有方向；VR180 的后半球是空的"。`z > 0` 的命中直接丢弃，交互射线穿过后方空区落到 backdrop 上。

俯视图（眼在球心）：

```
                    VR180 半球（前 180°）

                        · · · · · ·
                    ·                 ·
                  ·                     ·
                ·        画面内容        ·
               ·                         ·
              ·          ⚈ 眼            ·
      空 ←── ·      （球心，观看位）      ·  ──→ 空
   后半半球   ·                         ·    前半球
   （z > 0）   ·                       ·
                · · · · · ·

   ━━━━━━━━━━━━ 命中有效（z ≤ 0）━━━━━━━━━━━━
   ✗✗✗✗✗✗✗✗✗✗ 命中丢弃（z > 0，后半空）✗✗✗✗✗✗✗✗✗
```

**视点位移**：幕布中心 = `panel.to_global(Vector3.ZERO if FLAT else Vector3.FORWARD * SPHERE_RADIUS)`（`media_surface.gd:148`）；座位偏移按球半径换算（`media_surface.gd:171-172`），`view_offset() * SPHERE_RADIUS` 保证观看者始终像坐在球心。

### 10.5 VR180 的 MR 调光双路径

VR180 下有两条 MR 调光通路（`main.gd:12234-12237` 注释）：

```
VR180 播放
├── 普通模式
│   └── display.set_passthrough / dim_backdrop 眼缓冲罩
│       └── gamma 调光（本文第 6 节数据流）
└── video.vr_passthrough 模式
    └── vr_passthrough_view.gd 独立合成层透视

调光入口（Adjust Dimming 按钮）显示条件：
    display 相机透视 或 video.vr_passthrough  —— 两路径任一成立（main.gd:12236）
    注释强调不能用互斥分支，否则 VR180 普通播放会被误判为"调光不可用"
```

这也解释了历史提交 `4ad5fc0b`（VR180 下 MR 调光入口与滑条展开）和 `e06eaf20`（VR180 下点击调光按钮不管用）修的是哪条路径的判定。

### 10.6 维护提示

- 改调光黑罩视觉只看 `shaders/passthrough_dim.gdshader` + `xr_display.gd` 的 `_set_background()`；
- 改 VR180 幕布弧度/细分看 `media_surface.gd:121-126` 的 `Geometry.hemisphere()` 参数（半径、经纬细分、跨度）；
- 新增投影模式要同时动 `video_geometry.gd` 枚举、`media_surface.gd` mesh 构建、`main.gd:2836` 起的射线命中分支三处。

## 11. 附：新增播放场景指南（以"外太空"为例）

### 11.1 场景系统原理

播放场景（Background）分四类，注册点不同：

| 类型 | 成员 | 形态 |
|---|---|---|
| 建模房间 | `cinema` / `private_beach` / `magic_cottage` / `christmas_cabin` | `environments/<name>/room.tscn` 实例化为 host，实体模型 + 灯光挂在场景树 |
| 天空 panorama | `belfast` / `morning` / `night` | 一张 equirect 图贴 backdrop 球，`scenery.ready_sky()` 提供 |
| 无贴图 | `dark` / `passthrough` / `wireframe` | 纯色黑罩 / 相机透视 / 线框地板 |
| 自定义 | `custom` | 用户导入 panorama（`scene_import` 通道） |

数据流：

```
scenery_menu 选择背景
   ├─ 显示列表：scenery_menu.gd:16 BUILTINS（[[id, 显示名], ...]）
   └─ 逻辑状态：app_background.gd:18 CHOICES（[id, ...]）→ choice 变量
        ├─ 天空型：scenery.ready_sky() / panorama
        │      └─ main.gd:10921-10926 display.set_scenery(sky/panorama, yaw, mat)
        └─ 房间型：加载 environments/<name>/room.tscn
               └─ host 实例（Node3D 子树：模型 + 灯光 + Marker3D 交互点）
                      └─ main.gd:10915 display.set_scenery(host.background_environment.sky, ...)
                             └─ backdrop 球（R=900，本文 10.2 节）
```

**注意是双注册表**：菜单显示（`scenery_menu.gd:16` `BUILTINS`，带显示名）与逻辑枚举（`app_background.gd:18` `CHOICES`）是两张表，新增场景两边都要登记，顺序决定菜单排列。

辅助注册表（`scenery_menu.gd`）：
- `PREVIEWS`（`:19`）：哪些背景在菜单显示预览图；
- `BUILTIN_SCENES`（`:21`）：建模房间清单（`cinema`/`private_beach`/`magic_cottage`/`christmas_cabin`）；
- `BUILTIN_PLAIN`（`:22`）：无贴图清单（`dark`/`passthrough`/`wireframe`）。

### 11.2 现有房间场景解剖（christmas_cabin）

目录 `app/godot/environments/christmas_cabin/`：

| 文件 | 作用 |
|---|---|
| `room.tscn` | 主场景：ChristmasCabin(Node3D, cabin.gd) → MeshInstance3D 群（CabinInterior / ChristmasTree / Wreath / WinterPicture / StockingRack / Garlands…）+ Marker3D 交互点（groups: `cabin_stocking_targets` / `cabin_gift_shelves`） |
| `*.res` | ArrayMesh / Texture2D 资源（interior、timber、hearth、winter_view…），跨场景复用的贴图放 `magic_cottage/skins/` |
| `cabin.gd` / `gift_play.gd` | 场景行为脚本（extends Node3D；交互逻辑） |
| `*.gdshader` | 场景专用 shader：hearth.gdshader（炉火）、snow.gdshader（落雪）、gift_shadow.gdshader、varnished_planks.gdshader |
| `preview.res` | 菜单缩略图 |
| `*.uid` | Godot 4.7 资源 UID 文件，随资源一起提交 |

场景脚本契约（参照 `cabin.gd`）：`extends Node3D`；交互点用 Marker3D + 命名 group 暴露，外部按 group 查找（如礼物架、座位）。

### 11.3 新增"外太空"场景步骤

**第 1 步：资产目录**。新建 `app/godot/environments/outer_space/`：

- `room.tscn`：根节点 `OuterSpace(Node3D)` + `outer_space.gd`；内部放空间站/观景舱模型（MeshInstance3D）、冷色灯光、地球/陨石摆件；座位处放 Marker3D（group 如 `outer_space_seat`）供 SeatPlacement 对齐；
- `*.res`：模型与贴图资源；
- `*.gdshader`：可选特效（星点闪烁、地球缓慢自转、舷窗光晕）；
- `preview.res`：菜单预览图（出现在 PREVIEWS 时需要）；
- 全部资源让编辑器生成 `.uid` 并一起提交。

**第 2 步：sky**。外太空的背景是星空：给场景根节点挂 `WorldEnvironment`，`Environment.sky = PanoramaSkyMaterial`（equirect 星空图）——房间型的 backdrop 由 `main.gd:10915` 从 host 的 `background_environment.sky` 读取贴到 R=900 背景球；模型只建"观景舱内景"，舱外星空交给 panorama，不必建模整颗星球。

**第 3 步：注册（5 处）**

| # | 位置 | 改动 |
|---|---|---|
| 1 | `app_background.gd:18` | `CHOICES` 加 `"outer_space"` |
| 2 | `app_background.gd` | 仿 `CABIN_ROOM`（`:16`）加 `OUTER_SPACE_ROOM := "res://environments/outer_space/room.tscn"`，并按 christmas_cabin 的模式加存在性特判（参照 `:52` 回退、`:59` 可见性、`:67` 缓存清理、`:78` 分支、`:291` 资源缓存、`:297` 错误提示、`:323` loading 态） |
| 3 | `scenery_menu.gd:16` | `BUILTINS` 加 `["outer_space","Outer space"]`；`:19` `PREVIEWS` 加 `"outer_space"`；`:21` `BUILTIN_SCENES` 加 `"outer_space"` |
| 4 | `background_library.gd:12` | 相应 `MODES` 的 `default`/`choices` 按需加入（若要做某模式的默认场景） |
| 5 | `i18n/ui/*.json` ×6 | 菜单显示名走 I18n 时补 `\"Outer space\"` 各语言文案（zh.json 等） |

**第 4 步（可选）：场景设置项**。若外太空有可调参数（如 `nebula_intensity` 星云浓度、`earth_light` 地球反光强度）：把 key 加进 `main.gd:404` `ROOM_SCENE_SETTINGS`（设置写入守卫在 `main.gd:7863`），场景脚本里用 `settings.get_value("outer_space", key, default)` 读取；再在场控 UI（scenery_controller.gd / settings 面板）加控件。

**第 5 步：打包验证**。导出用 `export_filter="all_resources"`，`res://environments/outer_space/` 自动包含；跑 `tools/Build-Player.ps1` 出包，真机/模拟器（addons/xr-simulator）切换背景确认：缩略图、加载、sky 显示、座位对齐、调光（MR 黑罩叠在星空上，本文第 6 节链路不受影响）。

**第 6 步（可选）：构建门禁**。仿 `tests/test_cinema_build_gate.tscn` 加一个场景资源存在性测试，防打包丢资源。

### 11.4 外太空场景设计建议

- **星空 panorama**：8K equirect 星图（sRGB，注意 .import 关闭压缩或用无损，防星空色带）；
- **灯光**：主光冷白（模拟太阳）+ 低强度蓝色环境光（地球反光），与 christmas_cabin 的暖炉形成差异；
- **模型预算**：参考 `scene_import/scene_import_budget.gd` 的场景预算约束，合并静态网格、控制 draw call——一体机 GPU 上房间场景三角面建议保持在 cottage 同级；
- **交互点**：座位 Marker3D 必不可少（`SeatPlacement.offset(_seat_posture)` 对齐用，参照 `main.gd` `_try_align_cottage` 的模式）；
- **MR 兼容**：房间型场景天然兼容 MR 调光（dim_backdrop 叠在星空上），无需额外处理；若想支持"纯太空 passthrough"模式，把 choice 加进 `BUILTIN_PLAIN` 一类无贴图分支即可。

### 11.5 christmas_cabin 实例：运行时处理全流程

圣诞小屋是最完整的房间型场景范例，外太空场景照此复制即可。

**room.tscn 节点树**（`environments/christmas_cabin/room.tscn`，11 节点）：

```
ChristmasCabin (Node3D, cabin.gd)              ← 根节点 + 行为脚本
├── CabinInterior   (MeshInstance3D)           ← 小屋主体
├── ChristmasTree   (MeshInstance3D)
├── Wreath          (MeshInstance3D)
├── WinterPicture   (MeshInstance3D)
├── StockingRack    (MeshInstance3D)
├── Garlands        (Node3D)                   ← 装饰组
└── Marker3D 群（groups: cabin_stocking_targets / cabin_gift_shelves）← 交互点
```

配套文件：`carol/hearth/timber/winter_view` 等 `.res` 材质贴图、4 个专用 `.gdshader`（hearth 炉火 / snow 落雪 / gift_shadow / varnished_planks）、`preview.res` 菜单缩略图、`.uid`。

**六步处理链路**：

| 步 | 动作 | 代码位置 |
|---|---|---|
| 1 注册 | `CABIN_ROOM` 常量指向 room.tscn；菜单选 "christmas_cabin" 走存在性特判：不存在回退 night sky（`:52`）、报 "asset missing"（`:297`）、显示 loading 态（`:323`）；资源缓存在 `LoadCache`（`:291`）、清理（`:67`）、可见性（`:59`）、主分支（`:78`） | `app_background.gd:16,52-78,291-323` |
| 2 实例化 | `_apply_scene` 把 room.tscn 实例化为 `host`，挂到主场景树（VRPassthroughPlayer 之下，与代码构建的 UI 节点并列） | `main.gd` `_apply_scene` |
| 3 背景球 | 取 `host.background_environment.sky` → `display.set_scenery()` 贴到 R=900 backdrop 球；小屋窗外的雪景 panorama 由此显示 | `main.gd:10915` |
| 4 设置注入 | `ROOM_SCENE_SETTINGS` 场景项（`attic_style` / `background_yaw`）写入；cabin.gd 读取生效 | `main.gd:404`、守卫 `main.gd:7863` |
| 5 交互 | `gift_play.gd` 按 group 查找 Marker3D（礼物架点击播放），座位 Marker 供 `SeatPlacement.offset(_seat_posture)` 对齐 | `cabin.gd` / `gift_play.gd` |
| 6 替换 | 选其他背景时释放 host 子树（`free_children()` 级联），实例化新 room.tscn 挂回——主场景树不变 | `main.gd` `_apply_scene` |

**对照**：`magic_cottage` 是同通道兄弟场景（`environments/magic_cottage/`，贴图集中在 `skins/`），其资源曾丢失并靠 `f469c648` 的 vendor_recovered stub 机制恢复；christmas_cabin 资源完整无此问题。新场景若资源量大，可参照 magic_cottage 的恢复 stub 方案做兜底（见 `pd/MR全黑时抠图全黑问题分析与修复方案.md` 同目录的恢复资产文档）。

## 12. 附：背景切换原理实例——圣诞小屋 → 海滩

### 12.1 完整时序

```
scenery_menu 选择 "private_beach"
  └─ app_background.choice = "private_beach"（setter）
       ├─ 守卫：private_beach_available() 检查 res://environments/private_beach/beach_bundle.res
       │    存在（app_background.gd:45-46）；不存在则回退 "cinema"（:54）、菜单置灰（:61）
       └─ changed.emit()（app_background.gd:4）
            └─ main.gd:1029 _on_background_changed → _update_background()
```

`_update_background()`（main.gd）分五个阶段：

| 阶段 | 动作 | 关键代码 |
|---|---|---|
| 1 状态计算 | 覆盖判定（model_viewer/puzzle）、沉浸判定（视频 geometry ≠ FLAT）、alpha 抠像判定；得出 `show_room = 非沉浸 且 非纯透视 且 非覆盖` | `_update_background` 前半 |
| 2 卸载小屋 | choice ≠ christmas_cabin → 清小屋引用（`_cabin_gifts`/`_winter_picture`…）→ `christmas_cabin.queue_free()` → null；`_room_seat.reset()` 归还座位 rig；`_sync_cottage(false, show_room)` | `main.gd` 中段 |
| 3 延迟加载海滩 | `if background.choice=="private_beach": _late.need("beach")` —— 海滩走 `_late` 延迟实例化，不阻塞本次更新 | `main.gd` `_update_background` |
| 4 环境对象交接 | `cinema_environment` 在 `grand_cinema_environment` ↔ `beach_environment` 间切换：旧环境 `select(false)` + `set_presented(false)`（注释：先归还 level rig/screen，再让新场景捕获 origin）→ `wanted = beach_environment` → `select(true)` + `set_presented(show_room)` + `_sync_cinema_screen()` | `main.gd` `_update_background` |
| 5 天空与环境光 | 海滩激活：先把当前 `display.environment` 的 `ambient_light_source/color/energy` 三键存入 `_beach_ambient_saved`，再用海滩 host 的值覆盖（**海滩接管环境光**）→ `display.set_scenery(host.background_environment.sky, 0.0, host.backdrop_material)`；非海滩分支：恢复保存的环境光并清空，sky 回到 `scenery.ready_sky()` | `main.gd` `_update_background` 尾部 |

### 12.2 资源形态差异

| | christmas_cabin | private_beach |
|---|---|---|
| 资源文件 | `room.tscn` + 散件 `.res`/`.gdshader` | **`beach_bundle.res` 单文件 bundle**（`app_background.gd:46`） |
| 实例化方式 | main.gd 实例化 host 挂树 | `_late.need("beach")` 延迟加载，`beach_environment` 管理 |
| 环境光 | 不接管 display.environment | **接管** ambient 三键（保存/恢复成对出现） |
| 菜单守卫 | `ResourceLoader.exists(CABIN_ROOM)` 系列特判 | `private_beach_available()`（:45），失败回退 cinema |

### 12.3 关键设计点

- **先释放再接管**：小屋 `queue_free`、影院 `select(false)`、座位 `_room_seat.reset()` 都在新场景捕获 origin 之前完成，防止 rig 竞争（多处注释强调 "Restore … before … takes it over"）；
- **延迟加载**：海滩用 `_late` 机制，首次切换不阻塞 `_update_background` 返回；
- **环境光成对保存恢复**：`_beach_ambient_saved` 非空时保存、切走恢复，避免海滩的环境设置泄漏到其他背景；
- **重入防护**：`_background_updating` 标志 + "海滩关闭后最后一次 change" 的空转早退（`if _beach_active() and not beach_environment.beach.is_inside_tree(): return`），防止信号风暴。

对第 11 章新增场景的启示：房间型场景有两条实现范式——**room.tscn 散件式**（christmas_cottage，main.gd 直接实例化）和 **bundle 单文件式**（private_beach，环境对象托管 + 延迟加载 + 环境光接管）。外太空场景若资源重，建议走 bundle 范式。
