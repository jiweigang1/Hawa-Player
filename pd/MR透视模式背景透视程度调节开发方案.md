# MR 透视模式背景透视程度调节开发方案

> 适用版本：Thru3D Media Player v0.20.6（Godot 4.7.2 Compatibility / GLES3 + C++ OpenXR 合成层）
> 目标平台：Meta Quest 3 / PICO 4 等支持 OpenXR `XR_ENV_BLEND_MODE_ALPHA_BLEND` 的 MR 头显（兼容现有 QIYU / Wave 回退路径）
> 文档状态：已实施并完成本轮缺陷订正；真机验收待执行

---

## 1. 背景与现状分析

### 1.1 需求描述
在 **MR 透视模式（Passthrough，即现实摄像头画面作为环境背景）** 下播放视频时，目前现实环境只有“完全可见（全透视）”一种状态。在光线较亮或环境杂乱时，现实背景会干扰观影沉浸感；在夜间或需要专注时，用户又希望保留部分环境感知（如看到身边的人或物体轮廓）。

本需求旨在：
1. 在 **本地视频播放** 和 **网页浏览器视频播放** 进入 MR 透视状态时，提供 **“透视程度”** 调节能力。
2. 调节范围从 **全透视（100%，现实环境原样可见）** 连续过渡到 **纯黑（0%，现实环境完全被黑色遮挡）**，中间档位按感知亮度近似线性压暗现实环境。
3. **仅压暗视频窗口之外的现实背景**，视频画面本身、字幕、菜单 UI、手柄射线的亮度与色彩完全不受影响。
4. 本需求针对 **MR 环境透视（Passthrough）**，不是调整 AI 人像抠图 / Alpha / ChromaKey 的蒙版透明度。

### 1.2 现有 MR 透视与视频渲染架构（基于代码走查）

#### （1）OpenXR 环境混合模式切换
- `app/godot/scripts/xr_display.gd:184-185`：`supports_passthrough()` 检测设备是否支持 `XR_ENV_BLEND_MODE_ALPHA_BLEND`。
- `app/godot/scripts/xr_display.gd:187-211`：`set_passthrough(enabled)` 在 `ALPHA_BLEND` 与 `OPAQUE` 之间切换 `xr.environment_blend_mode`。
- `app/godot/scripts/main.gd:10167-10243`：`_update_background()` 计算 `wants_passthrough = alpha or temporary_passthrough or scenery.choice == "passthrough"`，统一驱动 `display.set_passthrough(passthrough)`。

#### （2）MR 模式的三个现有入口
1. **全局背景透视**：场景菜单 `app/godot/scripts/scenery_menu.gd:15` 中的 `["passthrough", "Passthrough"]`，将环境背景设为现实摄像头。
2. **临时全透视（Temporary Passthrough）**：`app/godot/scripts/main.gd:10515-10524` 切换 `temporary_passthrough`；播放平面/3D 视频时显示会话底栏，播放沉浸 VR 视频（360/180）时调用 `_enter_vr_passthrough()`（`main.gd:10818-10842`），隐藏所有常规菜单，仅显示头动跟随的 `app/godot/scripts/vr_passthrough_menu.gd`（当前仅有“退出临时透视”按钮）。
3. **窗口透视（Window Passthrough）**：`app/godot/scripts/passthrough_window.gd`，保持虚拟房间背景（`display.set_keep_scenery(true)`），仅在窗口挖空处露出摄像头。

#### （3）透明眼缓冲与相机跟随背景球
- `app/godot/scripts/xr_display.gd:255-277`：`_set_background(transparent)` 在透视或存在合成层时设置 `viewport.transparent_bg = true`、`environment.sky = null`、`environment.background_color = Color(0, 0, 0, 0)`。
- `app/godot/scripts/xr_display.gd:41-61`：`attach_backdrop()` 在 XR 相机下挂载半径 900 m 的 `backdrop` 球体，材质为 `app/godot/shaders/layer_backdrop.gdshader`，通过 `sorting_offset = -1.0e7` 在 opaque 队列最后绘制，被前方场景深度剔除。
- **关键约束**：`layer_backdrop.gdshader` 当前 **只写 `ALBEDO`、不写 `ALPHA`**，因此留在 opaque 渲染队列；若在同一个着色器中直接引入 `ALPHA`，Godot 会将其永久转入 transparent 队列，破坏 `set_backdrop_last()` 的深度剔除优化，并可能与 `web_browser_surface.gd:148` 中 `render_priority = 25` 的挖洞材质产生排序耦合。

#### （4）本地视频与网页视频的两条渲染路径
- **路径 A：OpenXR 原生合成层（Composition Layer）**
  - 本地视频：`mpv_video_display.gd` 通过 `VideoLayer`（`OPAQUE` / `SOURCE_ALPHA`）将解码画面提交给 `native/xr-layer/video_layer.cpp`。
  - 网页视频：`web_browser_layer.gd:115-141` 通过 `WebBrowserLayerNative` / `browser_layer.cpp` 提交原生层（`sort_order = -7`）。
  - 此时视频画面位于眼缓冲 **之下**，眼缓冲除 UI 外均为透明。
- **路径 B：Godot 眼缓冲（Eye Buffer）直接绘制**
  - 本地视频：曲面屏、3D SBS/TAB、VR 360/180、未启用合成层或回退场景下，由 Godot 空间网格/着色器直接绘制到眼缓冲。
  - 网页视频：`QiyuController.sharp`、VIVE Wave（`web_browser_layer.gd:117-118`）或 2D 页面模式下，由 `web_browser_page.gd` 绘制到眼缓冲。

### 1.3 现状不足
当前 `_set_background(true)` 将背景清为 `Color(0, 0, 0, 0)`，现实摄像头以 100% 亮度直接进入人眼，缺少对 **非视频区域现实背景亮度** 的连续调节手段。

---

## 2. 改造目标与验收标准（DoD）

1. **连续可调**：提供 0% ~ 100% 的“透视程度”滑条（步进 5%，默认 100%）。100% 为全透视，50% 现实背景感知亮度约减半（对应线性光透过率约 21.8%），0% 现实背景完全变为纯黑。
2. **视频与 UI 零影响**：无论处于 0% 还是中间任意档位，本地视频（平面 / 曲面 / 3D / VR360）、网页视频、字幕、播放器菜单、手柄激光指针的显示亮度与色彩均与调节前完全一致。
3. **全路径覆盖**：同时覆盖 **本地视频** 与 **网页视频**；同时覆盖 **OpenXR 合成层路径** 与 **Godot 眼缓冲路径**。
4. **入口可达且按需显隐**：本地与网页底部快捷栏均新增 **“MR 透明度”按钮**，点击弹出竖向滑块直接拖动连续调节（无阶梯预设按钮）；**该按钮仅在 MR 透视模式下显示**，非 MR 透视模式自动隐藏。
   - 本地视频播放模式：位于 **画中画（Picture in Picture）按钮左侧**。
   - 网页视频模式：位于 **2D 转 3D 按钮右侧**，交互与 3D 强度竖向滑条一致。
   - 沉浸 VR 视频临时透视：主菜单隐藏时，头动跟随的 `vr_passthrough_menu.gd` 上保留滑条，无需退出透视即可调节。
5. **状态持久化与兼容**：配置持久化保存；未设置过的老用户默认 100%（行为与现网完全一致）；退出透视或切回影院/暗色/海滩背景后自动失效且不残留黑色遮罩。
6. **性能无回退**：100% 全透视档位不增加任何 Draw Call 与着色开销；非 100% 档位仅增加 1 个共享低模球体的绘制，头显刷新率（72/90/120 Hz）无明显波动。

---

## 3. 总体方案设计

### 3.1 核心原理：OpenXR `ALPHA_BLEND` 下的眼缓冲背景调光

在 `XR_ENV_BLEND_MODE_ALPHA_BLEND` 模式下，头显运行时（Runtime）最终将应用提交的画面与现实摄像头画面进行预乘 Alpha 合成。以下 `C` 均表示线性光颜色：

```text
C_{final_linear} = C_{eye_premult_linear} + (1 - A_{eye}) × C_{camera_linear}
```

设用户在 UI 上选择的 **透视程度为 `p`**（`p ∈ [0, 1]`，`p = 1` 全透视，`p = 0` 纯黑）。`p` 是感知亮度目标，不能直接作为线性光透过率。为补偿显示端近似 Gamma 2.2 的转换，定义：

```text
q = pow(p, 2.2)    # 摄像头线性光透过率
t = 1.0 - q        # 黑色遮挡度 / Shader blackness
```

在眼缓冲中、视频与 UI 之下，绘制一个覆盖整个视野的黑色背景层，输出：
- `ALBEDO = vec3(0.0)`（纯黑）
- `ALPHA = t`

此时各区域的合成结果如下：

| 区域 | 眼缓冲内容 | 最终线性光合成结果 | `p = 1 (q=1, t=0)` | `p = 0.5 (q≈0.218, t≈0.782)` | `p = 0 (q=0, t=1)` |
| --- | --- | --- | --- | --- | --- |
| **视频外现实背景** | `RGB = 0, A = t` | `(1 - t) × C_{camera_linear} = q × C_{camera_linear}` | 原样现实 | 线性光约 21.8%，感知亮度约 50% | 纯黑 |
| **合成层视频**（本地 VideoLayer / 网页 WebBrowserLayer） | 合成层覆盖在眼缓冲之上，`A = 1` | `C_{video}` | 原亮度 | 原亮度 | 原亮度 |
| **眼缓冲视频 / UI / 字幕** | 不透明像素 `RGB = C_{ui}, A = 1` | `C_{ui} + (1 - 1) × C_{camera_linear} = C_{ui}` | 原亮度 | 原亮度 | 原亮度 |

因此 50% 档不再对应 `ALPHA = 0.5`，而是对应 `ALPHA ≈ 0.782`；经显示端近似反变换后，感知亮度才约为 50%。

该方案 **无需修改任何视频解码、色彩管理、抠图或 C++ 合成层代码**，对本地与网页、合成层与眼缓冲四条路径天然统一。

### 3.2 渲染方案选型对比

| 方案 | 实现方式 | 优点 | 缺点 / 风险 | 结论 |
| --- | --- | --- | --- | --- |
| **方案 A：独立调光球（推荐）** | 新增 `passthrough_dim.gdshader` 与 `dim_backdrop` 节点（共享现有 900 m `SphereMesh`），在透明眼缓冲中输出 `(0, 0, 0, t)` | 一处改动覆盖本地+网页、合成层+眼缓冲；不触碰 C++/JNI 与视频着色器；100% 档零开销 | 需处理与窗口透视、QIYU 自绘透视的边界 | **采用** |
| 方案 B：修改 `Environment.background_color` 的 Alpha | 将 `_set_background` 中的 `Color(0,0,0,0)` 改为 `Color(0,0,0,t)` | 代码极少 | 当存在合成层时 Godot 强制 `transparent_bg = true` 且依赖背景球绘制，各 Runtime 对 Clear Color Alpha 与合成层叠加行为不一致，不可靠 | 不单独采用 |
| 方案 C：修改视频着色器 / C++ 合成层外部加黑底 | 在 `video_layer.cpp`、`browser_layer.cpp`、各 `video_*.gdshader` 中分别处理 | 无 | 改动点分散（C++、JNI、Kotlin、多套 GLSL），且无法覆盖网页眼缓冲回退路径，维护成本高 | 不采用 |
| 方案 D：直接改 `layer_backdrop.gdshader` 输出 `ALPHA` | 在现有背景球着色器中增加 `ALPHA = t` | 复用节点 | 会使现有虚拟背景球从 opaque 队列永久变为 transparent 队列，破坏 `xr_display.gd:56-61` 的 opaque 排序与深度剔除优化 | 不采用 |

### 3.3 参数与配置定义
- **配置存储**：在应用共享 `settings`（`ConfigFile`）中新增节与键：
  - `[passthrough]` → `level`：浮点数 `0.0 ~ 1.0`，表示透视程度，**默认 `1.0`（全透视）**。
  - 读取时做 `clampf(value, 0.0, 1.0)` 与非有限数（NaN/Inf）保护。
- **共享策略**：本地视频与网页视频默认 **共享同一个全局 MR 透视程度**（符合系统级环境亮度的用户直觉）。配置键独立预留，后续若需拆分，仅需增加 `video_level` / `browser_level` 覆盖逻辑。
- **运行时值**：内部统一传递 `blackness = 1.0 - pow(level, 2.2)` 给渲染层，UI 层显示 `roundi(level * 100)`。`level` 表示感知亮度，Gamma 2.2 用于换算 Alpha 混合所需的线性光遮挡率。

### 3.4 UI 效果示例与交互原型

#### （1）三档透视效果对比图
按项目真实配色绘制的效果示意：现实房间背景随透视程度连续压暗，而视频屏幕、字幕与 UI 保持 100% 原亮度。

![MR 透视模式背景透视程度效果对比](images/mr_passthrough_effect_levels.svg)

#### （2）UI 设置界面设计稿
覆盖本地播放器菜单、VR 沉浸视频临时透视头动面板、网页浏览器底部快捷栏竖向滑条三个入口，均复用现有 `UiTheme`（`#111318` 面板 / `#8AEDC4` 强调色 / 白色圆形滑块 / `↺` 重置按钮），**不包含任何阶梯预设按钮**：

![MR 透视程度 UI 设置界面设计稿](images/mr_passthrough_ui_mockups.svg)

#### （3）可交互 HTML 原型
浏览器直接打开 [MR透视程度调节UI原型.html](MR透视程度调节UI原型.html)（纯离线单文件，无外部依赖）：
- 顶部提供 **“MR 透视模式 / 影院虚拟背景”** 切换开关：切到非 MR 透视模式时，两端快捷栏的 **“MR 透明度”按钮自动隐藏**，调光球同步失效；
- 本地视频页签：在 **画中画（PIP）左侧** 显示 **“☀ MR 透明度”** 按钮，点击弹出竖向滑块；
- 网页视频页签：在 **2D 转 3D 右侧** 显示 **“☀ MR 透明度”** 按钮，点击弹出竖向滑块（与 3D 滑块互斥切换）；
- VR 沉浸临时透视面板保留横向滑条，所有滑块均为 0% ~ 100% 连续调节，无阶梯按钮。

#### （4）核心控件文本线框图（对照实现）
```text
本地视频播放模式（仅 MR 透视模式显示 MR 按钮）：
        ┌──────────┐
        │   60%    │
        │    ●     │   ← 点击展开竖向滑块（顶部百分比，底部 ↺ 100%）
        │  ↺ 100%  │
        └────┬─────┘
   ┌────────┐ ┌────────┐ ┌──────┐ ┌──────┐ ┌──────┐
   │☀ MR透明度│ │ 画中画 │ │ 关闭 │ │媒体库│ │ 回正 │  ...
   └────────┘ └────────┘ └──────┘ └──────┘ └──────┘
     ↑ 新增（x=-0.42）  ↑ PIP（x=-0.28）

网页浏览器模式（仅 MR 透视模式显示 MR 按钮）：
                         ┌──────────┐
                         │   80%    │
                         │    ●     │   ← 与 3D 强度滑条互斥展开
                         │  ↺ 100%  │
                         └────┬─────┘
   [边框] [聚焦] [人像] [2D转3D] [☀ MR透明度] [键盘] [画质]
                                 ↑ 新增（x=0.375，紧邻 3D 右侧）
```

---

## 4. 详细改动方案

### 4.1 渲染层：新增调光着色器与 `xr_display.gd` 控制

#### （1）新增 `app/godot/shaders/passthrough_dim.gdshader`
创建一个轻量的透明黑色球体着色器（不采样全景图、不做色彩运算）：
```glsl
shader_type spatial;
// Draws a dimmed black veil over the real-world camera in MR passthrough.
// Kept in the transparent pass with depth writes disabled: opaque video/scene
// pixels already wrote closer depth and reject this sphere; transparent UI and
// video quads draw afterwards because of sorting_offset = +1.0e7.
render_mode unshaded, cull_front, depth_draw_never, blend_mix, shadows_disabled, fog_disabled;

uniform float blackness : hint_range(0.0, 1.0) = 0.0;

void fragment() {
    ALBEDO = vec3(0.0);
    ALPHA = blackness;
}
```

#### （2）修改 `app/godot/scripts/xr_display.gd`
1. **新增成员与初始化**（在 `attach_backdrop()` `xr_display.gd:41-54` 中一并创建）：
   - `var passthrough_level := 1.0`
   - `var dim_backdrop: MeshInstance3D`
   - `var _dim_material: ShaderMaterial`
   - 复用 `backdrop.mesh`（同一个 900 m `SphereMesh`，不增加网格内存）创建 `dim_backdrop`，关闭阴影投射，设置 `dim_backdrop.sorting_offset = 1.0e7`（在透明队列中按最远处理，保证最先绘制，后续透明视频/UI 覆盖其上），初始 `visible = false` 并 `parent.add_child(dim_backdrop)`。
2. **新增设置接口**：
   ```gdscript
   func set_passthrough_level(value: float) -> void:
       if not is_finite(value): return
       var clamped := clampf(value, 0.0, 1.0)
       if is_equal_approx(clamped, passthrough_level): return
       passthrough_level = clamped
       if environment: _set_background(applied_passthrough)

   static func _passthrough_blackness(level: float) -> float:
       return 1.0 - pow(level, 2.2)
   ```
3. **修改 `_set_background(transparent: bool)`**（`xr_display.gd:255-277`）：
   - 计算调光是否生效：
     ```gdscript
     var blackness := _passthrough_blackness(passthrough_level)
     var dim := transparent and not keep_scenery and not preview and blackness > 0.001
     ```
   - 原有 `backdrop.visible = (layer and not transparent) or keep` 保持不变。
   - 新增：
     ```gdscript
     if dim_backdrop:
         dim_backdrop.visible = dim
         if dim: _dim_material.set_shader_parameter("blackness", blackness)
     ```
   - 当 `passthrough_level == 1.0`（默认）时，`dim` 恒为 `false`，`dim_backdrop` 不提交渲染，与现有逻辑完全等价。
4. **感知亮度 Gamma 补偿（2026-12-23 非线性修复）**：
   - 原实现 `blackness = 1.0 - level` 让 Alpha 透过率随滑条线性变化，但 Alpha 衰减的是线性光，显示端还会经过近似 Gamma 2.2 的转换。因此原感知亮度约为 `level^(1/2.2)`：50% 档仍约 73% 感知亮度，低亮度端下降斜率又快速增大，形成“前段偏亮、后段突然变暗”。
   - 修正为 `camera_transmission = pow(level, 2.2)`、`blackness = 1.0 - camera_transmission`。显示端近似还原后，感知亮度与滑条 `level` 一致；映射在 `[0, 1]` 连续、单调，0% 与 100% 端点行为不变。
   - Gamma 换算只放在 `xr_display.gd` 这一处，UI、配置和 Shader 不重复补偿；不增加帧间平滑，避免掩盖曲线问题并引入拖动延迟。

   | 滑条档位 | 原感知亮度（约） | 新线性光透过率 | 新感知亮度（约） |
   | --- | ---: | ---: | ---: |
   | 100% | 100% | 100% | 100% |
   | 80% | 90% | 61% | 80% |
   | 50% | 73% | 22% | 50% |
   | 20% | 48% | 3% | 20% |
   | 0% | 0% | 0% | 0% |

### 4.2 全局状态、持久化与场景协同：`main.gd`

1. **读写与提交接口**：
   - `func _passthrough_level() -> float`：优先读取 `settings.get_value("passthrough", "level", 1.0)`；非法值回退 `1.0`。
   - `func _preview_passthrough_level(value: float) -> void`：拖动滑条过程中实时调用 `display.set_passthrough_level(value)`，**不频繁写盘**，并把同一个临时值同步到播放器、沉浸 VR 面板和全部浏览器窗口。
   - `func _commit_passthrough_level(value: float) -> void`：松手/确认时写入 `settings.set_value("passthrough", "level", clamped)` 并保存配置，同时调用 `_preview_passthrough_level(clamped)` 统一刷新各入口。
   - 启动初始化时（`display` 就绪后）调用一次 `display.set_passthrough_level(_passthrough_level())`。
   - **唯一状态规则**：`settings` 只保存松手提交后的值；拖动期间以 `display.passthrough_level` 为实时值。`WebBrowserWindow.mr_opacity_level` 与控件中的 `mr_level` / `_mr_preview` 都只是同一值的界面缓存，不另存浏览器专属配置。
   - **浏览器同步时机**：`_on_web_browser_opened()` 与 `window_created` 都立即调用 `set_mr_state()`，不能只等 `_update_background()`；主界面预览时也必须回同步所有浏览器窗口。
   - **浏览器提交链路**：`WebBrowserPanel` 提供 `mr_level_previewed` / `mr_level_committed` 信号，主界面显式连接到上述两个方法。禁止通过 `browser.menu` 猜测主界面类型，因为该字段实际指向 `LibraryMenu`。
2. **与各 MR 入口的协同规则**：
   - **全局背景透视（`scenery.choice == "passthrough"`）与临时全透视（`temporary_passthrough`）**：`transparent == true` 且 `keep_scenery == false`，调光球直接生效。
   - **AI 人像透视 / Alpha / ChromaKey（`alpha == true` 且 `keep_background == false`）**：此时同样处于 `ALPHA_BLEND` 现实透视状态，调光球同步压暗人像之外的现实背景，行为一致；`alpha_keep_background == true`（保留虚拟房间）时 `transparent == false`（非纯透视分支），调光球不显示，保留原虚拟房间。
   - **窗口透视（`passthrough_window.on() == true` 且 `keep_scenery == true`）**：窗口外为虚拟房间背景，调光球不覆盖虚拟房间；窗口挖空处保持原全透视，避免破坏虚拟房间光照一致性。
   - **诊断上报**：在 `main.gd:11730` 附近的显示状态诊断字典中增加 `"passthrough_level": display.passthrough_level`，便于导出日志排查。

### 4.3 本地视频 UI：`player_menu.gd` 与 `vr_passthrough_menu.gd`

#### （1）本地视频播放底部快捷栏 `app/godot/scripts/player_menu.gd`
在底部快捷栏 `_draw_bar_shortcuts()`（`player_menu.gd:1436-1451`）中新增 **“MR 透明度”按钮**，位于 **画中画（PIP）按钮左侧**：
```text
[☀ MR 透明度]   [画中画]   [关闭]   [媒体库]   [回正]   ...
   ↑ 新增           ↑ 现有 PIP
  x = -0.42        x = -0.28  (y = 0.215，半径 0.08m)
```
- **新增控件 ID**：在 `const PIP := 998000` / `PIP_COUNT := 998010`（`player_menu.gd:56`）后新增：
  - `const MR_OPACITY := 998011`（快捷栏圆形按钮）
  - `const MR_OPACITY_RAIL := 998012`（竖向滑块命中区）
  - `const MR_OPACITY_RESET := 998013`（底部 `↺ 100%` 重置按钮）
  - `var _mr_opacity_open := false`
- **布局坐标**：在 `player_menu.gd:1438` 的 `_round(PIP, "pip", Vector2(_pip_button_x(), 0.215), 0.08, ...)` 之前插入：
  ```gdscript
  var mr_visible: bool = bool(_state.get("mr_passthrough_active", false))
  if not mr_visible: _mr_opacity_open = false
  if mr_visible:
      _round(MR_OPACITY, "passthrough", Vector2(-0.42, 0.215), 0.08, true, I18n.t("MR opacity"))
      if _mr_opacity_open:
          _buttons.back().base_color = SELECTED
          # 在 (-0.42, 0.215) 正上方绘制竖向滑块（复用 _draw_depth() 的轨道/滑块样式）
          _draw_mr_opacity_rail(Vector2(-0.42, 0.215))
  ```
  由于 PIP 原本是快捷栏最左侧按钮，MR 按钮隐藏时左侧不留空位，快捷栏布局与现网完全一致。
- **点击与滑块交互**：
  - 点击 `MR_OPACITY`：切换 `_mr_opacity_open`，展开时关闭 `_pip_open` 与 `_depth_open`（互斥）。
  - 竖向滑块中心位于 `Vector2(-0.42, 0.455)`，尺寸 `Vector2(0.16, 0.40)`：顶部 `"%d%%"` 标签，白色圆形滑块，底部 `↺ 100%` 按钮；渲染层级 `render_priority += 20` 确保浮于视频与挖洞之上。
  - 拖动滑块实时发送 `setting_preview_requested.emit("passthrough_level", fraction)`，松手发送 `setting_requested.emit("passthrough_level", fraction)`。
- **显隐条件**：仅当 `_state.get("mr_passthrough_active", false)` 为 `true` 时创建并显示该按钮（由 `main.gd:12084` 附近向 `_menu_state()` 注入，判定为 `display.applied_passthrough and not display.keep_scenery`）。
- **状态缓存**：将 `_state.get("passthrough_level", 1.0)` 与 `_state.get("mr_passthrough_active", false)` 加入 `player_menu.gd:2790` 的刷新键。

#### （2）沉浸 VR 视频临时透视面板 `app/godot/scripts/vr_passthrough_menu.gd`
- 当前面板仅有退出按钮（`vr_passthrough_menu.gd:9-13`）。在退出按钮上方增加一个横向滑条（复用项目通用 `slider` / `choices` 控件，宽度约 `0.42 m`，高度 `0.06 m`），面板整体高度相应增加 `0.09 m`。
- 交互信号复用现有 `action_requested` / `setting_requested`（`main.gd:10844-10852` 已连接处理），让用户在 360/180 视频临时透视时转头即可调节，调节后面板保持头动跟随不消失。

### 4.4 网页视频 UI：`web_browser_effect_controls.gd` 2D 转 3D 右侧按钮

在底部快捷栏的 **2D 转 3D 按钮（`DEPTH`）右侧** 新增 **“MR 透明度”按钮**，点击弹出竖向滑块，交互完全对齐现有 `DEPTH → STRENGTH` 竖向滑条：

```text
                         ┌──────────┐
                         │   80%    │  ← 顶部百分比数值（value_label，"%d%%"）
                         │    ●     │  ← 白色圆形滑块（knob，0.03m），薄荷绿轨道填充
                         │  ↺ 100%  │  ← 底部按钮：一键恢复全透视（替代 3D 面板的 OFF）
                         └────┬─────┘
   [边框] [聚焦] [区域] [人像] [2D转3D] [☀ MR透明度] [键盘] [画质]
          x=-0.375  -0.225   -0.075   0.075     0.225     0.375↑新增   0.525   0.675
```

具体改动点（均在 `app/godot/scripts/web_browser_effect_controls.gd`）：
1. **新增控件 ID 与状态**：
   - 新增 `const MR_OPACITY := 986037`（图标按钮）、`const MR_OPACITY_RAIL := 986038`（滑块命中区）、`const MR_OPACITY_RESET := 986039`（底部 `↺ 100%` 按钮）。
   - 新增 `var mr_open := false`、`var mr_visible := false`、`_mr_knob` / `_mr_value_label` 等节点引用。
2. **快捷栏布局与显隐**（`web_browser_effect_controls.gd:223-314`）：
   - 读取宿主窗口的 MR 状态：`WebBrowserWindow.set_mr_state(active, level)` 同时写入 `mr_visible`、`mr_level` 与 `_mr_preview`；新建窗口和打开浏览器时必须主动执行首次同步。**非 MR 透视模式下不创建 `MR_OPACITY` 按钮，且强制 `mr_open = false`。**
   - `MR_OPACITY` 放置在 **`DEPTH`（`x = 0.225`）正右侧 `Vector2(0.375, 0)`**，尺寸同为 `Vector2(0.12, 0.12)`。
   - 将后续按钮依次右移 `0.15 m`：`KEYBOARD` `0.375 → 0.525`、`PICTURE` `0.525 → 0.675`（及后续 `HAND_LOCK` 等），所有按钮统一通过代码计算 `x = base_x + (0.15 if mr_visible else 0.0)`，保证 MR 按钮隐藏时后续按钮回到原位、不留空隙。
   - 同步更新 `reveal_bounds()`（`web_browser_effect_controls.gd:187`）：根据 `mr_visible` 动态返回宽度 `1.21` 或 `1.06`，确保快捷栏背景框与鼠标/射线命中区域完整匹配。
3. **点击与竖向滑块逻辑**（复用 `DEPTH` / `set_strength_open()` 模式）：
   - 点击 `MR_OPACITY`：调用 `set_mr_open(not mr_open)` 展开/收起竖向滑块；展开时调用 `set_strength_open(false)` 收起 3D 强度滑条（两者互斥）。
   - 竖条位于 `x = 0.375` 正上方，尺寸复用 `RAIL = Vector2(0.16, 0.40)`，复用 `_raise_rail()`（`web_browser_effect_controls.gd:308-314`）将 `menu_hole_priority` 设为 `29`、`render_priority` 提升 `+20`，浮于网页合成层与挖洞之上。
   - 滑块位置 `fraction = passthrough_level`（顶部 100% 全透视，底部 0% 纯黑）；底部按钮为 `↺ 100%` 一键重置。
4. **指针命中、拖拽与提交**：
   - `press_pointer()`（`web_browser_effect_controls.gd:350-361`）：命中 `MR_OPACITY_RAIL` 时记录 `_rail_pointer = id` 并立即更新数值。
   - `drag_pointer()` / `finish_drag()`：拖动中调用 `host._preview_mr_level(fraction)`，由窗口发出 `browser.mr_level_previewed`，主界面接收后实时压暗现实背景并同步各入口；松手调用 `host._commit_mr_level(fraction)`，通过 `browser.mr_level_committed` 持久化保存。
   - 外部同步发生在拖动中时，只刷新现有 `_mr_preview`、轨道和滑块位置，不调用会释放捕获节点的 `refresh()`；松手提交后再重建布局。
   - 复用 `_sync_rail_hold()`（`web_browser_effect_controls.gd:290-295`）：手柄按住滑条 250ms 后自动隐藏周围按钮，松手后恢复，防止误触相邻图标。
5. **自动化测试适配**：扩展 `app/godot/tests/test_web_browser_effect_controls.gd`，覆盖 `mr_visible = true/false` 两种状态下按钮顺序、`reveal_bounds()` 宽度及 HD 捕获按钮遍历。

### 4.5 多语言文案 `app/godot/i18n/translations.json`
新增以下键值（按现有 JSON 结构补齐 `en` / `zh` / `zh_Hant` / `ja`）：
- `"MR opacity"`：`"MR 透明度"` / `"MR 透明度"` / `"MR 透明度"`
- `"Passthrough background hint"`：`"100% 为全透视，0% 为纯黑背景，不影响视频亮度"`

### 4.6 特殊平台适配与降级策略
1. **QIYU VR700 / 奇遇（`qiyu_sxr.gd`）**：
   - 该平台无标准 OpenXR `ALPHA_BLEND`，由 `qiyu_sxr.gd:75-80` 的 `platform.draw_qiyu_sxr(_room_size)` 直接将系统摄像头画面绘制进眼缓冲。
   - 若 `dim_backdrop` 位于摄像头画面之后则无法压暗摄像头。适配方案：在 `draw_qiyu_sxr` 之后、视频绘制之前，或由 `qiyu_sxr.gd` 在全屏摄像头 quad 上叠加 `blackness` 黑色蒙版（或调用 `_room` 的暗化参数）。首阶段可将 QIYU 列为二期适配项，UI 在该平台隐藏或提示不支持。
2. **VIVE Wave / 不支持 `ALPHA_BLEND` 的设备**：
   - `supports_passthrough()` 为 `false` 时本就无法开启 MR 透视，滑条不显示，无额外影响。
3. **桌面 Preview 模式（`display.preview == true`）**：
   - 无真实摄像头，调光球不生效（`not preview`），避免将桌面预览背景意外变黑。

---

## 5. 性能与兼容性评估

1. **零开销默认档**：默认 `level = 1.0`（`blackness = 0`）时 `dim_backdrop.visible = false`，不产生 Draw Call，不执行片段着色，现有性能基线完全不变。
2. **低开销中间档**：开启调光时仅增加 1 个低模球体（复用现有 `SphereMesh`）的透明绘制；由于 `sorting_offset = +1.0e7` 使其最先绘制，后续视频/UI 覆盖区域无额外无效混合；900 m 半径 + `depth_draw_never` + 默认深度测试确保被前方实体场景/视频深度剔除。
3. **色彩与 HDR 安全**：调光仅作用于眼缓冲透明背景像素的 Alpha 通道，不进入视频 `color_grade`、锐化、Anime4K 或 HDR→SDR 链路，不会引起视频色偏或带宽增加。
4. **兼容性**：不修改 `native/` 下任何 C++ 合成层代码与 Android 插件接口，无需重编 `libquest_video_layer.so`，降低原生崩溃风险。

---

## 6. 测试与验收方案

### 6.1 自动化测试
1. **新增单元测试 `app/godot/tests/test_passthrough_level.gd`**：
   - 默认值检查：清空配置后 `_passthrough_level() == 1.0`，`dim_backdrop.visible == false`。
   - 边界与容错：输入 `-0.5`、`1.5`、`NaN`、`"abc"` 时正确钳制或回退，不崩溃。
   - 持久化：提交 `0.35` 后重新加载 `ConfigFile`，值保持 `0.35`；`xr_display._set_background(true)` 后 `dim_backdrop.visible == true` 且 Shader 参数 `blackness == 1.0 - pow(0.35, 2.2)`；切回 `transparent = false` 后隐藏。另以 1% 步长检查全行程连续、单调且无端部跳变。
   - 预览不写盘：`_preview_passthrough_level()` 只改运行时值，不触发磁盘写入。
2. **UI 测试扩展**：
   - 扩展 `render_portrait_distance_menu.gd` / 新增 `render_passthrough_level_menu.gd`：验证 `player_menu.gd` 与 `vr_passthrough_menu.gd` 在 `passthrough_active = true/false` 下滑条的显隐、百分比文本（`0%` / `50%` / `100%`）及拖动事件分发。
   - 扩展 `test_web_browser_settings.gd` / `render_web_browser_settings.gd`：验证网页设置面板中滑条与 `alpha_keep_background` 的联动状态。
3. **浏览器 MR 状态回归**：
   - 已开启 MR 后创建或打开浏览器窗口，不切换 MR 开关，入口立即显示。
   - 浏览器预览实际修改 `display.passthrough_level`，松手提交写入同一个 `[passthrough] level`。
   - 播放器、多个浏览器窗口及已展开滑条的 `_mr_preview` 始终一致；拖动中同步不释放捕获节点。
4. **回归命令**：
   使用仓库现有 Godot 4.7.2 无头测试入口运行新增测试及现有 `test_alpha_background.gd`、`test_web_browser_effect_controls.gd`、`test_web_browser_background_transition.gd`，确保全部通过。

### 6.2 真机验收矩阵（以 Quest 3 为主）

| 编号 | 场景 | 渲染路径 | 操作步骤 | 预期结果 |
| --- | --- | --- | --- | --- |
| 1 | 本地 2D 平面视频 + 全局背景 Passthrough | OpenXR 合成层 | 场景切到 Passthrough，打开播放器菜单拖动滑条 100% → 50% → 0% | 现实背景从清晰→半暗→纯黑；视频、字幕、菜单亮度完全不变；松手后重启应用设置保留 |
| 2 | 本地 3D SBS / 曲面屏视频 + 临时透视 | 眼缓冲 / 合成层 | 开启临时透视，调节滑条各档位 | 曲面屏外现实背景连续变暗，屏幕内 3D 画面无变暗、无黑边残留 |
| 3 | 本地 VR 360/180 视频 + 临时透视 | 眼缓冲 | 进入沉浸播放 → 开启临时透视 → 在头动面板上拖动滑条 | 头动面板正常跟随，现实背景在 0%~100% 间变化，视频球面亮度不变；退出透视后恢复影院背景 |
| 4 | 网页视频全屏播放（如 B 站 / YouTube）+ MR 透视 | WebBrowserLayer 合成层 | 浏览器全屏播放视频，在网页设置中调节透视程度 | 网页窗口外现实背景变暗至纯黑，视频画面与网页 UI 不受影响 |
| 5 | 网页 2D 眼缓冲回退路径 + MR 透视 | 眼缓冲 | 强制走 `web_browser_page.gd` 路径播放并调节 | 网页四边形外背景正常调光，无 `blend_mul` 挖洞冲突 |
| 6 | 性能压测 | 全部 | `level = 1.0` 与 `level = 0.5` 各播放 10 分钟，观察 FPS 叠加层 | 1.0 档与现网帧率一致；0.5 档帧率波动在 1 FPS 以内，无发热降频异常 |
| 7 | 已开启 MR 后进入浏览器 | 全部 | 先开启 MR，再直接打开浏览器，不关闭、重开 MR | 每个新窗口立即显示 MR 调节入口 |
| 8 | 浏览器调节与跨入口同步 | 全部 | 分别拖动播放器和浏览器滑条，并同时观察两个入口 | 现实背景实时变化，两处百分比始终一致，松手后重启仍保持最后提交值 |
| 9 | 拖动中外部同步 | 全部 | 浏览器滑条拖动期间，从播放器改变数值 | 浏览器滑块跟随同一数值，不丢失捕获、不中断拖动 |

---

## 7. 实施步骤与改动文件清单

### 7.1 推荐实施顺序
1. **第一步（渲染底座）**：新增 `passthrough_dim.gdshader`，修改 `xr_display.gd` 增加 `dim_backdrop` 与 `set_passthrough_level()`。
2. **第二步（状态打通）**：修改 `main.gd` 完成配置读写、启动恢复、菜单状态注入与信号响应。
3. **第三步（本地视频 UI）**：修改 `player_menu.gd` 与 `vr_passthrough_menu.gd`，接入预览与提交逻辑。
4. **第四步（网页快捷栏 UI）**：修改 `web_browser_effect_controls.gd`，新增“透视”按钮与竖向调光滑条（复用 `DEPTH`/`STRENGTH` 交互）。
5. **第五步（文案与测试）**：更新 `translations.json`，新增 `test_passthrough_level.gd` 及渲染测试，完成 Quest 3 真机回归。
6. **第六步（可选平台扩展）**：评估并实施 QIYU VR700 自绘透视的调光适配。

### 7.2 文件清单汇总

| 类型 | 文件路径 | 改动说明 |
| --- | --- | --- |
| 新增 | `app/godot/shaders/passthrough_dim.gdshader` | 输出 `RGB=0, ALPHA=blackness` 的透明调光球着色器 |
| 修改 | `app/godot/scripts/xr_display.gd` | 创建 `dim_backdrop`，新增 `set_passthrough_level()` 与 `_passthrough_blackness()` Gamma 映射，更新 `_set_background()` |
| 修改 | `app/godot/scripts/main.gd` | 配置读写/提交、启动恢复、菜单状态注入、诊断字段 |
| 修改 | `app/godot/scripts/player_menu.gd` | 底部快捷栏画中画（PIP）左侧新增“MR 透明度”按钮与竖向滑块，仅 MR 透视模式显示 |
| 修改 | `app/godot/scripts/vr_passthrough_menu.gd` | 沉浸临时透视头动面板增加调光滑条 |
| 修改 | `app/godot/scripts/web_browser_panel.gd` | 提供 MR 预览/提交信号，向全部窗口同步 MR 状态 |
| 修改 | `app/godot/scripts/web_browser_window.gd` | 缓存同一 MR 值，同步 `_mr_preview`，通过面板信号预览与提交 |
| 修改 | `app/godot/scripts/web_browser_effect_controls.gd` | 2D 转 3D 按钮右侧新增“MR 透明度”按钮与竖向滑块，仅 MR 透视模式显示，后续按钮动态顺延 |
| 修改 | `app/godot/i18n/translations.json` | 新增中英文等多语言文案 |
| 新增/修改 | `app/godot/tests/test_passthrough_level.gd` | 配置、渲染状态、浏览器入口与跨入口同步测试 |
| 修改 | `app/godot/tests/test_web_browser_background_transition.gd` | MR 已开启时进入浏览器、实际调光、多窗口同值与持久化集成测试 |

---

## 8. 本次缺陷修复订正（2026-12-23）

初版方案遗漏了浏览器窗口生命周期、宿主类型和预览态同步，导致以下三个问题。实现以本节及上述已订正段落为准：

| 问题 | 根因 | 订正后的实现 |
| --- | --- | --- |
| 已开启 MR 时进入浏览器不显示调节入口 | MR 状态只在 `_update_background()` 中推送给当时已经存在的窗口，新窗口保持默认关闭状态 | 在 `_on_web_browser_opened()` 和 `window_created` 中，用当前 `display.passthrough_level` 立即初始化相关窗口 |
| 浏览器调节无效 | 窗口通过 `browser.menu._preview_passthrough_level()` 调用主界面，但 `browser.menu` 实际是 `LibraryMenu`，条件判断始终不成立 | `WebBrowserPanel` 新增预览/提交信号，`main.gd` 显式连接；窗口只发信号，不猜测宿主类型 |
| 播放器与浏览器显示两个值 | 主界面预览没有回同步浏览器，且 `set_mr_state()` 只更新 `mr_level`，已展开滑条实际读取的 `_mr_preview` 仍是旧值 | 预览、提交、打开窗口都走同一同步链路，同时更新 `mr_level` / `_mr_preview`；浏览器字段仅为缓存，不单独持久化 |

补充约束：拖动预览可能触发背景状态刷新，此时配置里仍是松手前的旧值。最终必须以本次实时预览值重新同步各入口，不能从配置把界面覆盖回旧值。拖动中收到外部同步时，只更新现有滑块，不重建控件树。

新增回归结果：
- `test_passthrough_level.gd`：34 项检查通过。
- `test_web_browser_background_transition.gd`：47 项检查通过。
- `tools/Test-Source.ps1` 本轮在编辑器导入阶段被 OpenXR 临时 DLL 的原生 stderr 阻断，未进入全量用例，因此不标记为全量通过；上述核心回归已使用同一 Godot 可执行文件直接运行。
- 真机结果仍需按 6.2 节验收矩阵填写。

---

## 9. 感知亮度非线性修复回归（2026-12-23）

- `test_passthrough_level.gd`：36/36 通过，覆盖实际 Shader 黑度参数、感知亮度还原、端点与 1% 全行程步进。
- `test_alpha_background.gd`：82 项检查通过。
- `test_web_browser_background_transition.gd`：47 项检查通过。
- `test_web_browser_effect_controls.gd`：137 项检查通过。
- 上述结果来自 PC Headless 自动化测试；Gamma 2.2 是显示链路近似值，仍需在目标 MR 设备上按 6.2 节进行全行程目视验收。
