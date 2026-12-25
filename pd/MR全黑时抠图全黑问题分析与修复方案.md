# MR 调为全黑时抠图全黑 —— 问题分析与修复方案

> 状态：已核实根因，未实施修复
> 涉及模块：MR 透视程度调节（passthrough dim）、RVM 人像抠图（Alpha/cutout）、OpenXR 合成层（compositor layer）

---

## 1. 问题现象

在 MR 透视模式下播放 RVM 抠图（Alpha）视频时，把「MR 透视程度」滑条调到最左（全黑，level = 0）：

- 预期：真实世界相机画面全黑，视频抠出的人像区域正常显示；
- 实际：**整个人像抠图区域也变成全黑**，只剩下同样画在眼缓冲里的 UI 可见。

中间档位同理会被整体压暗（只是 0 档最直观）。

## 2. 前置概念：眼缓冲与合成层

OpenXR 运行时最终把「好几叠画面」按 order 从底到顶叠给眼睛看。理解本 bug 只需要区分其中两叠：

### 2.1 眼缓冲（eye buffer / projection layer）

- App 每帧正常 3D 渲染的目标——场景里所有 mesh、UI、shader 都画在这张渲染目标上，左右眼各一张；
- 在合成栈中 order 固定为 0，位于所有合成层之上（最靠近眼睛），所以 UI 永远显示在最上层；
- 优点：想画什么画什么，Godot 场景照常吃透；缺点：全分辨率渲染，费 GPU。

### 2.2 合成层（compositor layer）

- 不经过 App 渲染管线的独立「贴片」：App 只提交一张纹理（swapchain）加位置/大小/弯曲/order，由 runtime 的合成器直接叠入最终画面；
- 本项目用的是 quad layer（平面/圆柱面视频），order 为负数，全部位于眼缓冲之下；
- 优点：不过渲染管线、省电省 GPU、画质好（runtime 直接采样，常带超采样/锐化）；缺点：一层一张纹理、名额有限、能力依赖 runtime 扩展。

### 2.3 本项目各画面成分的归属

```
 order   内容                        来源
──────  ──────────────────────────  ──────────────────────────
   0    眼缓冲：UI、MR 调暗黑罩      Godot 每帧渲染（scene 渲染）
       （order 0 = 眼缓冲，位置最高）

 -32    视频层（抠图后的人像）        runtime 合成，纹理来自 mpv
 -33    mask 层（RVM 抠图蒙版）       runtime 合成，纹理来自 RVM
 -34    （方案 B 的独立调暗层）       runtime 合成，纯黑纹理 × alpha

  底    真实相机（passthrough）       摄像头实拍
```

要点：**眼缓冲只有一叠、永远最高；合成层可以有多叠、按 order 排队、都在眼缓冲之下**。
MR 调暗黑罩画在眼缓冲（order 0）里——这意味着只要视频也上合成层（-32/-33），黑罩在合成顺序上就必然压在视频头上，这是本 bug 的几何基础。

## 3. 结论（根因）

**不是 RVM 模型输出变黑，也不是抠图 alpha 被乘了调暗系数，而是合成顺序（compositor layer order）层面的覆盖。**

MR 调暗的实现是一个画在**眼缓冲（eye buffer）**里的半透明黑色球罩（dim veil）。而眼缓冲在 OpenXR 合成器栈中固定位于 order 0——**在所有视频合成层之上**。当 MR 调到全黑时，黑罩 alpha = 1（完全不透明黑），眼缓冲整个 FOV 变成不透明黑色，把下方由 mask 层 + 视频层合成的 RVM 抠图结果完全盖住。

RVM 数据通路本身是干净的，可排除模型/shader 内因。

## 4. 证据链

### 4.1 调暗罩画在眼缓冲内

`app/godot/shaders/passthrough_dim.gdshader:1-14`：

```glsl
// Dims the real-world camera behind the eye buffer in MR passthrough.
// Drawn in the transparent pass with a positive sorting_offset so it lies beneath
// transparent video surfaces and UI; opaque video/scene pixels reject it by depth.
render_mode unshaded, cull_front, depth_draw_never, blend_mix, shadows_disabled, fog_disabled;

uniform float blackness : hint_range(0.0, 1.0) = 0.0;

void fragment() {
    ALBEDO = vec3(0.0);
    ALPHA = blackness;
}
```

注意 shader 注释里的设计前提：「transparent video surfaces and UI」也画在眼缓冲里、且在 transparent pass 中后画（靠 `sorting_offset` 保证），黑罩才能被视频/UI 盖过去。**这个前提对合成层路径不成立**。

`app/godot/scripts/xr_display.gd:58-68`：调暗罩是挂在 XR 相机下的 900m 球（`BACKDROP_RADIUS`），`sorting_offset = 1.0e7` 保证它在眼缓冲 transparent pass 里最先画。

### 4.2 level → blackness 换算：全黑 = 完全不透明

`app/godot/scripts/xr_display.gd:250-254`：

```gdscript
# 感知滑条值转线性光遮蔽（gamma 2.2）
static func _passthrough_blackness(level: float) -> float:
    return 1.0 - pow(level, 2.2)
```

level = 0（滑条最左/全黑）→ blackness = 1 → 眼缓冲每个像素都是不透明黑。

### 4.3 `dim` 判定不含「视频在合成层上」标志（关键缺陷点）

`app/godot/scripts/xr_display.gd:243-266`：

```gdscript
func _set_background(transparent: bool) -> void:
    var layer := (video_layer or menu_layers or browser_layer or pc_layer or book_layers) and not preview
    var keep := transparent and keep_scenery and backdrop != null
    var blackness := _passthrough_blackness(passthrough_level)
    # 调光罩仅在 MR 透传开启、未保留虚拟场景、非预览模式且确有压暗量时显示。
    var dim := transparent and not keep_scenery and not preview and blackness > 0.001
    if dim_backdrop:
        dim_backdrop.visible = dim
        if dim: _dim_material.set_shader_parameter("blackness", blackness)
```

第 245 行已经算出 `layer` 标志（视频/菜单等在合成层上），但第 259 行的 `dim` 条件**没有使用它**。当视频走合成层时，黑罩不可能只罩住相机而绕开视频层——此时黑罩只会盖住下层所有内容。

### 4.4 层序：眼缓冲（0）在 mask 层（-33）与视频层（-32）之上

`app/godot/scripts/video_layer.gd:14, 33-37, 44`：

```gdscript
const ORDER := -32        # beneath overlays, ordered PiP pairs, menus (-6..-3), then projection
## XR_FB_composition_layer_alpha_blend: a mask layer beneath the video writes
## destination colour x (1 - m) and destination alpha m; the video above adds its colour x m.
const MASK_ORDER := -33   # beneath the video (ORDER), above whatever the mask keeps (passthrough)
...
var debug_order := 0 # debug builds: a positive order draws the layers over the eye buffers
```

`debug_order` 的注释明确了 order 语义：**眼缓冲固定在 order 0**。合成栈自底向上为：

```
真实相机 → mask 层(-33，抠掉人像区域、写 dst_alpha=m) → 视频层(-32，人像颜色×m) → 眼缓冲(0，含调暗黑罩) → UI(眼缓冲内)
```

黑罩是 900m 球 + `depth_draw_never`，眼缓冲里没有任何东西能在视频 quad 对应的像素上挡住它（视频 quad 根本不在眼缓冲里，它在 -32 层）→ 调暗黑罩覆盖整个眼缓冲 FOV。blackness = 1 时，下层的人像颜色被完全遮蔽。

#### 图 1：bug 场景 —— MR 全黑 + 合成层抠图（Quest 默认路径）

合成栈按 order 从底到顶合成，**order 越大越靠近眼睛**；眼缓冲固定为 0，始终在所有合成层之上：

```
        ↑
 【眼睛·观看者】← 合成结果由此进入眼睛（order 越大越靠近眼睛）
 order
──────┬──────────────────────────────────────────┐
      │                                          │
   0  │  眼缓冲                                  │
      │  ┌────────────────────────────────────┐  │
      │  │ 调暗黑罩：blackness=1 → α=1 全黑   │  │ ← 不透明黑，
      │  │ UI（画在眼缓冲里，罩子之上，可见） │  │   盖住下方
      │  └────────────────────────────────────┘  │   所有层
      │                                          │
 ─32  │  视频层：RVM 抠出的人像（color × m）      │ ← ✗ 被完全
      │                                          │   遮挡（全黑）
 ─33  │  mask 层：写 dst_alpha = m               │ ← ✗ 被完全
      │                                          │   遮挡
      │  真实相机画面                            │
      │                                          │
──────┴──────────────────────────────────────────┘
```

黑罩是 900m 球 + `depth_draw_never`，而视频 quad 根本不在眼缓冲里（在 -32 层），
所以眼缓冲内没有任何东西能挡住黑罩 → 整个 FOV 变不透明黑 → 抠图结果全黑。

#### 图 2：正常场景 —— 抠图视频画在眼缓冲内（无 XR_FB alpha_blend 的运行时）

```
        ↑
 【眼睛·观看者】← 合成结果由此进入眼睛（order 越大越靠近眼睛）
 order
──────┬──────────────────────────────────────────┐
      │                                          │
   0  │  眼缓冲（transparent pass，按 sorting 排序）│
      │  ┌────────────────────────────────────┐  │
      │  │ UI                                 │  │
      │  ├────────────────────────────────────┤  │ 后画（sorting_offset
      │  │ 视频 quad（RVM 抠图 blend 输出）   │  │  大）盖住黑罩 → 正常
      │  ├────────────────────────────────────┤  │ 先画，被视频/UI
      │  │ 调暗黑罩（blackness，仅罩相机区）  │  │ blend 覆盖
      │  └────────────────────────────────────┘  │
      │                                          │
      │  真实相机画面                            │
──────┴──────────────────────────────────────────┘
```

这就是 `passthrough_dim.gdshader` 注释中「Drawn in the transparent pass with a positive
sorting_offset so it lies beneath transparent video surfaces and UI」成立的前提——
**视频也画在眼缓冲里**。合成层路径下此前提失效，即本 bug。

#### 图 3：方案 B 修复后的合成栈 —— 黑罩下沉为独立调暗层（order -34）

```
        ↑
 【眼睛·观看者】← 合成结果由此进入眼睛（order 越大越靠近眼睛）
 order
──────┬──────────────────────────────────────────┐
      │                                          │
   0  │  眼缓冲：UI 等（不再有黑罩）             │
      │                                          │
 ─32  │  视频层：RVM 抠出的人像（color × m）      │ ← 正常显示
      │                                          │
 ─33  │  mask 层：写 dst_alpha = m               │
      │                                          │
 ─34  │  调暗层（独立 compositor 层，黑罩下沉到此）│ ← 只盖住
      │                                          │   真实相机
      │  真实相机画面                            │
──────┴──────────────────────────────────────────┘
```

黑罩不再经过眼缓冲，而是从「眼缓冲上方」移到「mask 层下方」，只覆盖真实相机，
既保留 MR 调黑能力，又不会遮挡抠图视频层。

### 4.5 Quest 上抠图走合成层路径（bug 的暴露条件）

`app/godot/scripts/mpv_video_display.gd:6198-6203`：

```gdscript
## Alpha may stay on the layer: allowed by the platform, and the runtime blends layers by the mask
## (XR_FB_composition_layer_alpha_blend). Without that blend the video layer would show uncut, so
## Alpha uses the eye buffers instead.
func _layer_alpha() -> bool:
    return not insta360_recording() and not alpha_over_scenery and not portrait_requested() \
        and _layer_alpha_allowed and video_layer != null and video_layer.alpha_blend
```

支持 `XR_FB_composition_layer_alpha_blend` 的 Quest 设备上，RVM 抠图的 mask 与 alpha 留在合成层上做；此时视频 quad 不在眼缓冲，黑罩的排序设计失效。

### 4.6 排除 RVM 数据通路内因

- `app/godot/shaders/video_rvm_pair.gdshader:281`：抠图输出 `ALPHA = edge_alpha(texture(alpha_texture, ...).r)`，与 passthrough level 无任何 uniform 耦合；
- `native/rvm/rvm_mnn_backend.cpp`：只处理解码视频帧，收不到任何 passthrough 调暗参数。

### 4.7 放大器：拖 MR 滑条会自动切入抠图模式

`app/godot/scripts/main.gd:11811-11818` 附近：一旦 level < 0.999 就自动关闭 `alpha_keep_background`，把视频切入抠图（cutout）模式，使该 bug 在「调 MR + RVM」场景必然暴露。

### 4.8 佐证：眼缓冲路径没有此问题

当运行时不支持 `XR_FB alpha_blend` 时，`_layer_alpha()` 为 false，抠图视频改在眼缓冲里用 `video_rvm_pair.gdshader` 渲染。此时 `sorting_offset = 1.0e7` 的设计意图成立：黑罩先画、视频 quad 后画 blend 覆盖。所以 **bug 只出现在合成层路径（Quest 默认路径）**，与「在 Quest 上必现」的现象吻合。

### 4.9 实测佐证：浏览器播放「抠图 vs 不抠图」行为差异

浏览器场景的实际观察，与本根因分析完全吻合：

| 场景 | MR 调到全黑的表现 |
|---|---|
| 浏览器播放视频，**不开抠图** | 视频正常显示，**无任何遮挡** |
| 浏览器播放视频，**开 RVM 抠图** | 人像区域全黑，**人看不到**，仅 UI 可见 |

机制解释：

- **不抠图**：浏览器视频画面是画在**眼缓冲里**的 mesh（`web_browser_window.gd:598-606`：弯曲页面才上合成层 cylinder layer，其余 "drawn in the eye buffer"）。黑罩与视频同一渲染目标，靠 transparent pass 排序（黑罩 `sorting_offset=1e7` 先画垫底，视频后画压在其上）→ 同缓冲内视频永远在黑罩之上，无遮挡；
- **抠图**：视频离开眼缓冲，改走 mask 层（-33）+ 视频层（-32）的合成层路径（`mpv_video_display.gd:6198-6203`）。黑罩在眼缓冲（order 0），合成位置在视频层之上 → blackness=1 时人像区域 `视频×(1−1)=0` 全黑。

这一组对照是根因的**直接实验证据**：同一支黑罩，内容画在眼缓冲时不遮挡、内容上合成层时按 blackness 比例遮挡。同时印证：

- 方案 A（合成层场景隐藏黑罩）可立即恢复抠图下的人物显示；
- 方案 B（-34 独立调暗层）是既保留 MR 调黑、又不遮挡抠图视频的完整解。

## 5. 关键代码位置汇总

| 位置 | 作用 |
|---|---|
| `app/godot/shaders/passthrough_dim.gdshader:5-12` | 黑罩 shader：ALBEDO=0，ALPHA=blackness |
| `app/godot/scripts/xr_display.gd:58-68` | 黑罩球创建、`sorting_offset=1e7` |
| `app/godot/scripts/xr_display.gd:243-266` | level→blackness（gamma 2.2），`dim` 判定**不含合成层标志**（缺陷点） |
| `app/godot/scripts/video_layer.gd:14, 33-37, 44` | 层序：mask -33、视频 -32、**眼缓冲 0（最高）** |
| `app/godot/scripts/mpv_video_display.gd:6198-6203` | Quest 上 RVM 抠图走合成层（`_layer_alpha()`） |
| `app/godot/scripts/main.gd:11811-11818` | 拖 MR 滑条自动关 `alpha_keep_background`，切入抠图模式 |
| `app/godot/shaders/video_rvm_pair.gdshader:281` | 抠图 alpha 输出，与 passthrough 无耦合（排除内因） |

## 6. 修复方案

### 方案 B'：业界标准做法 —— 调暗相机层本身（Quest 首选）【已实施，真机实测结论见第 8 节】

> 实现：`xr_display.gd` 的 `_apply_passthrough_dim()`（`_set_background` 内优先调用）；滤镜可用时隐藏眼缓冲黑罩并禁用其合成层遮挡路径，不可用时回退原黑罩（含合成层保护）。
> 取值（已对照 GodotVR/godot_openxr_vendors 插件源码及官方示例核实）：brightness ∈ **[-100, 100]**（-100 = 全黑），映射 `brightness = −100 × blackness`；**contrast 与 saturation 的中性值均为 1.0**——误传 0 会把对比度归零并去饱和，画面呈灰色（初版实现的灰屏根因）。插件没有 `set_style` 方法，相机不透明度如需控制应走 `set_texture_opacity_factor(1.0)`。

业界共识是「**调暗相机层，不在内容上盖罩子**」——dim 是相机层的属性，不是盖在内容上的东西。眼缓冲固定 order 0 压在合成层之上是所有 runtime 共同的几何约束，业界没有「在眼缓冲画罩子调暗」的做法。

- **Meta Quest**：`XR_FB_passthrough` 扩展支持 `XrPassthroughBrightnessContrastSaturationFB`（挂在 `XrPassthroughStyleFB` 的 next 链），brightness ∈ [-100, 100]（-100 = 全黑），中性值 0，contrast/saturation 中性值 1.0，在 CIELAB（D65）空间运算。**只作用于真实相机层**，对 mask 层、视频层、眼缓冲完全无感——语义上正是「只压暗背景、人像不被压黑」，且零合成层名额消耗、不动合成栈。`textureOpacityFactor = 0` 等价于相机层整体透明，是达到全黑的另一条路。
- **Godot 侧**：OpenXR Vendors 插件的 `OpenXRFbPassthroughExtension` 提供一行封装 `set_brightness_contrast_saturation(brightness, contrast, saturation)`。本项目已在用该单例（`passthrough_relight.gd:156-157`、`xr_display.gd:738-741`），集成路径成熟。
- **数值映射**：`blackness = 1 − pow(level, 2.2)` → `brightness = −100 × blackness`；MR 全黑即 brightness = −100。已核实项目 vendored 插件（godotopenxrvendors 5.1.0）封装了 `set_brightness_contrast_saturation`，且项目已有 `OpenXRFbPassthroughExtension` 使用先例（`passthrough_relight.gd:156-157`）。
- **其他平台的同一思路**：visionOS 系统级 `SurroundingsEffect.dim(intensity:)`（「只调暗 passthrough 视频，不影响内容」）；Pico 新 OpenXR 插件（PICO 4 Ultra / OS 6）实现了 XR_FB_passthrough 相关扩展，BCS 可能可用，需实测确认。

**注意事项 / 待确认项**：

1. **插件版本**：当前 vendored 插件的 CHANGES.md 未提及 BCS、.so 未检出 brightness 符号，`set_brightness_contrast_saturation` 是否可用待确认，可能需要升级 godotopenxrvendors 插件版本；
2. **相机上屏方式**：BCS 只作用于显式 `XR_FB_passthrough` 层；需确认 MR 相机走的是显式 passthrough 层（项目的 `applied_passthrough` 链路与 FB 扩展并存，大概率成立）而非环境混合模式，需真机验证 style 生效；
3. **滑条手感**：BCS 在 CIELAB 空间运算，不能沿用 gamma 2.2 换算，感知曲线需重新标定；
4. **适用范围**：只对 MR 透传场景生效；虚拟场景（非透传）的背景调暗没有合成层冲突，现状无 bug，仍走眼缓冲路径。

### 方案 A：最小修复 —— `dim` 判定排除合成层场景

在 `xr_display.gd:259` 的 `dim` 条件中加入 `layer` 标志：

```gdscript
# 调光罩仅在 MR 透传开启、未保留虚拟场景、非预览模式、确有压暗量，
# 且内容画在眼缓冲里时显示；内容在合成层上时黑罩会盖住下层所有内容。
var dim := transparent and not keep_scenery and not preview and blackness > 0.001 and not layer
```

- 效果：视频走合成层时不再显示黑罩，MR 调黑只影响眼缓冲里的内容（UI 等），抠图视频保持原样；
- 代价：合成层场景下「MR 调黑压暗背景」的能力暂时缺失（真实相机不会被压暗）；
- 改动量：1 行，风险最低。

### 方案 B：结构性修复 —— 调暗改为独立 compositor 调暗层

把调暗从「眼缓冲内的球罩」改为一个独立的 compositor 调暗层：

- 新增一个调暗层，order 设为 `-34`（位于 mask 层 -33 之下、真实相机之上），使其在合成栈中只覆盖真实相机；
- 调暗程度通过该层的颜色/alpha（或一个纯黑纹理 × alpha swapchain）表达；
- 复用现有 `video_layer.gd` 的 Provider/层管理能力，占用一个 runtime layer 名额（注意 `runtime_layers` 容量预算）。

- 效果：合成层场景下 MR 调黑依然生效，且不会盖住抠图视频；
- 代价：占用一个合成层名额；需要处理层创建/销毁、调试 `debug_order`、不同 runtime 能力差异；改动面较大。

#### 方案 B 实现注意：不同 runtime 能力差异

本项目跑在多种 OpenXR runtime 上（Meta Quest 系、Pico、奇遇 QIYU 等），合成层能力不是齐套的。把黑罩改造成 -34 调暗层之前，必须逐项确认以下能力，决定调暗层是否可用、以及如何降级。

**与本修复相关的能力清单：**

| 能力 | 探测方式（代码位置） | 差异与影响 |
|---|---|---|
| 基础 compositor layer | platform.bind_video_layer(...) 返回值（video_layer.gd:289） | 所有目标 runtime 都支持；不支持时一切内容都走眼缓冲，黑罩现状没有 bug，无需调暗层 |
| XR_FB_composition_layer_alpha_blend | _enabled("OpenXRFbCompositionLayerAlphaBlendExtension")（video_layer.gd:284） | Meta Quest vendors 插件专有。只有它存在时抠图才走 mask+video 层对（mpv_video_display.gd:6203），也才存在「黑罩盖住抠图」的 bug——**-34 调暗层只需在该能力存在时启用** |
| 平台层 alpha 能力 | PlatformMethods.supports(platform, "video_layer_alpha") and platform.video_layer_alpha()（mpv_video_display.gd:782） | 由原生层按厂商实现单独上报；Pico / QIYU 等可能有自己的等价能力位，需各自验证 mask 层对是否同样走合成层 |
| 层数量上限 | video_layer_limits（video_layer.gd:290-293）→ runtime_layers | 各 runtime 不同；调暗层占 1 个 runtime 层名额，须纳入 runtime_layers 预算 |
| XR_KHR_composition_layer_color_scale_bias | video_layer.gd:85, 285 | 让颜色校正留在层上而非退回眼缓冲；调暗层不依赖它，但调暗 alpha 与它的 scale/bias 作用空间（线性光）要保持一致 |
| XR_FB_composition_layer_settings / image_layout | video_layer.gd:283-284 | Meta 专有的层设置与图像布局扩展；调暗层若用常规 swapchain 纹理可不依赖 |
| runtime 名称相关行为 | XRRuntimeName + OS.has_feature("pico")（video_layer.gd:295-299） | 项目已有按 runtime 白名单调整行为的先例（_surface_vertical_flip、cadence_runtime、hdr_surface_runtime）；调暗层如需格式或顺序特判，应沿用同一模式 |

**分层策略（按能力逐级降级）：**

1. **能力全开（Quest 默认）**：优先用 XR_FB_passthrough 的 BCS filter（方案 B'）调暗相机层本身，与抠图天然共存；BCS 不可用时再考虑 -34 调暗层（方案 B）；
2. **无 alpha_blend（Pico 等）**：抠图本就画在眼缓冲里、黑罩行为正常 → 维持现有眼缓冲黑罩，不调暗层；
3. **层名额耗尽**：runtime_layers 预算不足时，调暗层让位于视频/菜单层，降级为方案 A（合成层场景下隐藏黑罩）或关闭 MR 调黑；
4. **内容格式**：黑罩内容建议复用现有 picture swapchain 机制（纯黑 RGBA × alpha，见 video_layer.gd:21-23 的 PICTURE 槽位），避免引入新的 swapchain 格式要求；
5. **调试观测**：沿用 debug_order（video_layer.gd:44）在 debug 构建上把层画到眼缓冲之上，便于验证 -34 调暗层的实际合成位置。

### 建议

优先级：方案 B'（业界标准做法，Quest 首选，前提是 vendors 插件封装了 set_brightness_contrast_saturation）＞ 方案 A（1 行止血，无 passthrough 扩展的 runtime 兜底）＞ 方案 B（-34 调暗层，仅前两路都不可用时）。可先落地方案 A 消除「抠图全黑」的功能性 bug，方案 B' 随后作为正式修复。

## 7. 验证方式

1. Quest 设备上播放 RVM 抠图（Alpha）视频；
2. 打开 MR 透视，拖动「MR 透视程度」滑条从 1.0 到 0.0；
3. 预期（方案 A 后）：level = 0 时背景全黑，但抠图人像区域保持正常显示、不再被压黑；
4. VR180 抠图专项：重复点击 MR 调光按钮应交替展开/收起滑条；展开后拖动滑条，相机背景应按 `1.0 - level` 线性变化，且抠图人像不被遮挡；
5. 回归：非抠图视频、无 `XR_FB alpha_blend` 的设备路径、UI 可见性不受影响；打开其他设置面板或关闭播放菜单时，MR 滑条仍应正常收起。

---

## 8. 实施与真机实测记录（2026-12-26，Quest 3，adb logcat 实证）

### 8.1 vendor 路线实测结论

| 手段 | 实测结果 |
|---|---|
| XR_FB BCS brightness | contrast/saturation 中性值为 **1.0**（误传 0 会把对比度归零并去饱和 → 灰屏，已修复）；brightness 即使到 **-100**（blackness=1，日志证实已拖到 0%）背景仍**不到纯黑**，且调节手感非线性 → 不能承担「全黑」语义 |
| texture_opacity_factor | **可用**：普通视频与抠图（合成层）下均能调暗，只作用相机层、不遮挡视频。局限：opacity=0 时相机仍非纯黑（达不到全黑）。注：此前曾据「opacity=0 相机仍可见」误判为抠图下无效，经用户实测纠正——中间档调暗有效，仅全黑不达标 |
| 重要副作用 | 调用 FB passthrough 接口会让 wrapper 拉起**显式 passthrough 层**（`PassthroughApiManager: PT is: ON numLayers: 1`）；**无追踪时 Guardian 查询空间锚点失败**（`ANCHOR_QUERY_FAILED, dialog`，avc denied oculus_tracking_prop）→ 系统弹「需要开启追踪」。历史版本无追踪可启动，正因为没有这条显式层路径 |

### 8.2 当前代码状态

- `xr_display.gd::_apply_passthrough_dim`：入口 `head_tracking_mode() != HeadTrackingMode.FULL_6DOF` 直接 return false——**无追踪（3DoF）完全不碰 FB passthrough 接口，不再触发追踪弹框**；FB 路径当前为 `set_texture_opacity_factor(1.0 - blackness)`；不可用时回退眼缓冲罩 `veil = dim and not layer and not bcs`。
- `xr_display.gd::_passthrough_blackness`：由 gamma 2.2 改为**线性** `1.0 - level`（用户实测原映射手感非线性）。
- `main.gd::_mr_passthrough_active`：改为 `display.mr_passthrough_active() or _vr_passthrough_active()`，普通 MR 与 `video.vr_passthrough` 任一路径成立都提供 MR 控件。本次 VR180 抠图真机日志已确认按钮处理分支中的 `active=true`，且每次点击都进入了 `player_menu.gd` 的 `MR_OPACITY` 分支。
- `player_menu.gd`：定位到 VR180 抠图滑条无法展开的直接原因——该模式的 `spatial_video=true` 且 `_can_depth()=false`，`_draw()` 与 `_draw_bar()` 因而调用 `_close_depth_slider()`；原实现又顺带执行 `_mr_open=false`，导致点击后的 `refresh()` 立即收起 MR 面板。真机连续点击日志中的 `open_before=false` 与此完全吻合。现将该函数改为 `_close_depth_slider(close_mr: bool = true)`，仅上述两个深度能力检查传入 `false`；菜单导航、关闭面板等原有路径仍默认同时关闭深度与 MR 滑条。
- 诊断日志：`MRDIM:`（xr_display 调光链路、player_menu 按钮分支，以及视频窗口/VR180 菜单入口），待真机回归通过后移除。

### 8.3 未解决问题与后续确定性方向

1. **全黑达不到**：BCS 与 opacity 均实测无法压到纯黑。**用户已放弃全黑需求**——在此前提下 FB（texture_opacity_factor）方案即为可用方案：普通视频与抠图下均可调暗、线性映射生效、不遮挡合成层视频；
2. ~~抠图下调暗无效~~（结论已纠正，见 8.1）：抠图下 FB 调暗有效；
3. 仅当未来重新要求「全黑」时才需要确定性替代方案（不依赖 vendor 滤镜语义）：
   - 调光激活时让视频退出合成层、回眼缓冲渲染（`_layer_alpha()` 增加 mr_dimming 条件，main 在 preview/commit 时同步状态并触发 `open_local` 层重算），黑罩即可按原语义工作且不遮挡抠图；
   - 或方案 B：-34 独立合成调暗层，alpha=blackness，视觉语义与黑罩完全一致、可全黑、可线性。
