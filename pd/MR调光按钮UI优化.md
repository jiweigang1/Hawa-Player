# MR 调光按钮 UI 优化

> 基于 `app/godot/scripts/` 全量代码走查的透视（Passthrough）切换/开关按钮盘点，作为 MR 调光按钮 UI 优化的输入。
> 调查日期：2026-12-26

## 一、盘点结论

项目中透视切换/开关按钮共 **19 个**（不含设置页 switch 则为 18 个），分布在 **7 个功能模块**。其中全局底栏按钮（A 组）被所有 `extends ray_menu.gd` 的菜单复用，实际覆盖播放器、媒体库、看图、网页等几乎全部界面。

三个 MR 调光滑条本体不计入按钮数，但其入口按钮与重置按钮已计入（B/C/D 组）。

## 二、按钮清单

### A. 全局共享底栏（ray_menu.gd，被 player_menu、library_menu、recent_menu、scenery_menu、model_viewer_bar、book_bar、music_menu、pc_desktop、puzzle 等复用）— 4 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 1 | 临时透视/窗口透视 主开关 | `app/godot/scripts/ray_menu.gd:1190` | 常量 `TEMP_PASSTHROUGH := -1002`（26 行）；点击发 `temporary_passthrough`（729-739 行） |
| 2 | 全局透视（Full passthrough） | `app/godot/scripts/ray_menu.gd:1195` | 常量 `PASSTHROUGH_FULL := -1020`（46 行），悬停主按钮 450ms 展开 |
| 3 | 窗口透视（Window passthrough） | `app/godot/scripts/ray_menu.gd:1196` | 常量 `PASSTHROUGH_WINDOW := -1021`（47 行） |
| 4 | 重绘透视窗口 | `app/godot/scripts/ray_menu.gd:1198` | 常量 `PASSTHROUGH_REDRAW := -1022`（48 行），仅窗口模式且已有窗口时显示 |

行为分发：`app/godot/scripts/main.gd:11077-11096`（`passthrough_mode_full/window`、`passthrough_redraw`、`temporary_passthrough`；窗口模式走 `passthrough_window.gd`）。

### B. 本地视频播放器菜单（player_menu.gd）— 5 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 5 | AI 人像透视 | `app/godot/scripts/player_menu.gd:1587` | 圆钮，target 104 |
| 6 | 色键透视（ChromaKey） | `app/godot/scripts/player_menu.gd:3248` | `MODE_CHROMA := 170`（138 行）；点击发 `chroma_key`（4344-4346 行） |
| 7 | 片源 Alpha 蒙版透视 | `app/godot/scripts/player_menu.gd:3243` | `MODE_PACKED` |
| 8 | MR 透明度入口 | `app/godot/scripts/player_menu.gd:1644` | `MR_OPACITY := 998011`（49 行）；快捷栏 PIP 左侧，仅 `mr_passthrough_active` 时显示 |
| 9 | MR 重置 100% | `app/godot/scripts/player_menu.gd:879` | `MR_OPACITY_RESET := 998013` |

注：`player_menu.gd:859` 的 `MR_OPACITY_RAIL`（998012）为竖向滑条命中区，不计入。

### C. VR 沉浸视频临时透视头动面板（vr_passthrough_menu.gd）— 2 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 10 | 关闭临时透视 | `app/godot/scripts/vr_passthrough_menu.gd:37` | EXIT |
| 11 | MR 重置 100% | `app/godot/scripts/vr_passthrough_menu.gd:36` | 滑条旁 |

注：`vr_passthrough_menu.gd:39` 的 `TRACK` 为 MR 透明度横向滑条本体，不计入。

### D. 网页浏览器（web_browser_effect_controls.gd / web_browser_window.gd）— 4 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 12 | 人像透视 | `app/godot/scripts/web_browser_effect_controls.gd:237` | `MATTE := 986021`（3 行），底部效果快捷栏 |
| 13 | MR 透明度入口 | `app/godot/scripts/web_browser_effect_controls.gd:291` | `MR_OPACITY := 986037`（14 行）；2D 转 3D 右侧，后续按钮动态右移 0.15（281/284 行） |
| 14 | MR 重置 100% | `app/godot/scripts/web_browser_effect_controls.gd:375` | `MR_OPACITY_RESET := 986039` |
| 15 | AI 人像透视开关 | `app/godot/scripts/web_browser_window.gd:1022` | MATTE_TAB，浏览器设置页 switch 行 |

注：`web_browser_effect_controls.gd:377` 的 `MR_OPACITY_RAIL` 为滑条，不计入。

### E. 图片/看图界面（photo_menu.gd）— 1 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 16 | 人像透视 | `app/godot/scripts/photo_menu.gd:400` | `PHOTO_PORTRAIT := 418`（109 行）；点击发 `photo_portrait`（1050 行） |

### F. 电脑串流/连接电脑（pc_desktop.gd）— 2 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 17 | AI 人像透视 | `app/godot/scripts/pc_desktop.gd:1424` | 控制条瓦片按钮，target 74 |
| 18 | AI 人像透视 开/关 | `app/godot/scripts/pc_desktop.gd:1630` | `_effect_switch()`（1689 行 tab 2 调用），设置面板 switch |

### G. 场景菜单（scenery_menu.gd）— 1 个

| # | 按钮 | 位置 | 说明 |
|---|------|------|------|
| 19 | 透视背景卡片 | `app/godot/scripts/scenery_menu.gd:16` | `BUILTINS` 数组条目，卡片按钮由 `_card()`（904 行）创建，passthrough 图标在 923 行；将环境背景设为现实摄像头 |

> 各组合计：A4 + B5 + C2 + D4 + E1 + F2 + G1 = **19 个按钮**。其中 D 组 4 个含 1 个浏览器设置页开关；若只统计快捷栏/面板上的操作按钮（不含设置页 switch），则为 **18 个**。

## 三、与开发方案文档的核对

`pd/MR透视模式背景透视程度调节开发方案.md` 描述的入口与实际代码一致：

1. 本地播放器 PIP 左侧「MR 透明度」按钮 → `player_menu.gd:1644`，Reset 在 879 行，与文档 4.3 节吻合。
2. 网页 2D 转 3D 右侧「MR 透明度」按钮 → `web_browser_effect_controls.gd:291`，Reset 在 375 行，与文档 4.4 节吻合。
3. VR 沉浸临时透视面板滑条 → `vr_passthrough_menu.gd`（TRACK 滑条 + 36 行 Reset + 37 行退出按钮），与文档 4.3(2) 节吻合。
4. 文档 1.2 节所列 MR 三个入口（`scenery_menu.gd:16` 全局背景透视、`main.gd` temporary_passthrough、`passthrough_window.gd` 窗口透视）均与实际代码一致。

## 四、非按钮的透视触发入口（不计入按钮数）

- 手柄快捷键：`app/godot/scripts/controller_bindings.gd:79-80`（`passthrough_video` / `passthrough_photo` = "Temporary passthrough"）、`:91`（`alpha` = "Person passthrough"）。
- 物理键盘调试键：`app/godot/scripts/main.gd:1454-1455`（KEY_T → `_toggle_display()`，无视频/图片时在 dark ↔ passthrough 背景间切换，9193-9200 行）。
- 媒体库/播放器设置项（配置开关，非透视模式开关）：`library_menu.gd:5796`（Auto passthrough from filename）、`5779`（Keep background during passthrough）、`5801`（Alpha passthrough FPS limit）。

## 五、对 MR 调光按钮 UI 优化的启示

1. **入口收敛**：MR 调光入口按钮目前只有 3 处（B8、C、D13），但「重置 100%」按钮散在 3 个文件（`player_menu.gd:879`、`vr_passthrough_menu.gd:36`、`web_browser_effect_controls.gd:375`），图标/文案/交互需保持一致。
2. **显隐条件统一**：三处 MR 按钮均以 `mr_passthrough_active` / `mr_visible` 为显隐条件，优化时需同步检查 `main.gd` 的 MR 状态判定（`main.gd:12111-12113` 附近，两条透视路径任一成立即提供 MR 调光）。
3. **与透视模式按钮的互斥提示**：A 组底栏的临时/全局/窗口透视切换与 B 组的 AI 人像/色键/Alpha 透视存在互斥关系（见 i18n "Cannot switch during person passthrough"），UI 优化时需保留 hover 禁用提示。
4. **布局顺延逻辑**：网页端 MR 按钮插入后后续按钮动态右移（`web_browser_effect_controls.gd:281/284`），播放器端插入在 PIP 左侧，优化布局时需保持该顺延机制不破坏既有按钮坐标。

## 六、开发方案：底栏「Adjust dimming」调光按钮（已实现，2026-12-26）

### 6.1 需求

在全局共享底栏（`ray_menu.gd`，所有菜单复用）的透视主开关（`TEMP_PASSTHROUGH`）**左侧**新增一个圆形按钮，形状与透视主开关完全一致；新增后其它按钮整体左移让位。按钮名称为 **Adjust dimming**（调光）。

### 6.2 布局设计

底栏左侧以状态指示器（`device_status`）为锚点，原先预留 2 个圆钮槽位（跟随 + 透视开关）：

```
旧：[EYE_SWITCH] [FOLLOW] [TEMP_PASSTHROUGH]   [STATUS] ...
新：[EYE_SWITCH] [FOLLOW] [ADJUST_DIMMING] [TEMP_PASSTHROUGH]   [STATUS] ...
```

- 槽位预留数由 `2 * (FOOTER_DIAMETER + FOOTER_GAP)` 改为 `(3 if show_passthrough else 2) * (...)`，`ray_menu.gd:1081`。
- 透视主开关坐标 `centre` 固定为 `follow_left + 2.5D + 2G`（`ray_menu.gd:1191`）。只要透视开关显示，调光按钮即占据其左侧固定槽位；`FOLLOW`、`EYE_SWITCH` 随 `left` 计算自动左移一格。

### 6.3 显隐与状态

- **常显**：只要透视开关显示（`show_passthrough`），调光按钮即显示在开关左侧，不随透视开关状态隐藏。
- **启用条件** `dimming_enabled`：`on and supported and not alpha`（`ray_menu.gd:1201`）——透视已开启、设备支持、且未处于 AI 人像透视。禁用时悬浮提示区分三种原因：设备不支持（复用「Passthrough unavailable on this headset right now」）、透视未开启（新增键「Enable temporary passthrough first」）、人像透视中（复用「Cannot switch during person passthrough」）。
- **激活高亮**：`dimming_enabled and passthrough_level < 1.0` 时按钮带激活标记（半暗状态一目了然）。
- **悬浮提示**：启用时为 `I18n.t("Adjust dimming")`。

### 6.4 图标

自绘 `adjust_dimming`（`menu_icons.gd:141`）：圆形轮廓 + 左半圆实心填充 + 上下出射短线，表意「环境被压暗一半」，与 `passthrough`（眼睛）/`passthrough_window`（带框眼睛）同风格，24×24 viewBox、描边 1.7、圆角线帽。

### 6.5 交互行为（已被第七节悬停滑条方案取代）

~~单击循环切换全局 MR 调光档位~~ → 改为：单击或悬停展开纵向调光滑条，拖动连续调节（见第七节）。

### 6.6 改动文件清单

| 文件 | 改动 |
|------|------|
| `app/godot/scripts/ray_menu.gd` | 新增常量 `ADJUST_DIMMING := -1026`、`ADJUST_DIMMING_RAIL := -1027`、`DIMMING_RAIL_SIZE`；调光按钮常显绘制（`dimming_enabled` 三态禁用提示）；纵向调光滑条绘制/悬停/拖动/提交（见 7.2） |
| `app/godot/scripts/main.gd` | 菜单挂载点连接 `dimming_preview`/`dimming_commit` 到 `_preview_passthrough_level`/`_commit_passthrough_level`（10851-10852） |
| `app/godot/scripts/menu_icons.gd` | 新增 `adjust_dimming` 图标（141 行） |
| `app/godot/i18n/ui/zh.json` 等 6 个语言文件 | 新增 `"Adjust dimming"` 键值（zh「调整调光」、zh_Hant「調整調光」、ja「調光を調整」、de「Dimmen anpassen」、es「Ajustar atenuación」、ko「디밍 조절」）；新增 `"Enable temporary passthrough first"` 键值（禁用态提示，zh「请先开启临时透视」等） |

### 6.7 后续可选项

1. 档位表做成设置项（`passthrough.dim_stops`），供快捷循环场景使用。
2. QIYU 平台适配后需验证 `set_passthrough_level` 对该路径是否生效。

### 6.8 验收要点（已被 7.5 取代）

见 7.5。

## 七、开发方案：悬停展开调光滑条（移植 MR 透明度滑条）

### 7.1 需求

1. 复用 `music_quick_controls.gd` 的悬停展开交互模式（悬停 120ms 展开、离开 650ms 收起），但展开体为**纵向滑块**。
2. 滑块调节功能与旧「MR 透明度滑条」完全一致（拖动预览、松手提交、`settings passthrough.level` 持久化）。
3. **删除全部三个旧 MR 透明度滑条及其入口/重置按钮**：播放器菜单横条（player_menu.gd）、VR 头动面板横条（vr_passthrough_menu.gd）、网页快捷栏横条（web_browser_effect_controls.gd）。调光唯一入口收敛为底栏「Adjust dimming」。

### 7.2 实现：底栏纵向调光滑条（ray_menu.gd）

**交互模型**：点击或悬停（450ms dwell，复用 `PASSTHROUGH_DWELL_MS`）打开滑条；指针离开滑条区域 600ms 宽限（`PASSTHROUGH_GRACE_MS`）自动收起；与透视模式弹出菜单（`_passthrough_choices_open`）互斥，一方打开即关另一方。

**布局**：滑条绘制在调光按钮**正上方**，锚点 x = 调光按钮中心 x，y = 底栏顶 + 0.02；尺寸 `DIMMING_RAIL_SIZE = (0.09, 0.26)`，不遮挡 FOLLOW/EYE_SWITCH 与状态指示器。

**结构**（与旧 player_menu 横条同构，仅方向转 90°）：
- 透明命中按钮 `ADJUST_DIMMING_RAIL`（`_button`，整轨可抓）
- 面板底 + 百分比标签 + 轨道槽（`UiTheme.color("track")`）
- ACCENT 填充 + 旋钮（`_style_slider_marker`）

**指针链路**（全部复用 ray_menu 现有钩子）：
- `update_pointer`：拖动中（`_dimming_hand == hand`）独占射线，`project_pointer` 命中后 `_set_dimming_at(y)`；`frac = (bottom - 0.01 - y) / RAIL_H`，`snappedf(0.01)`，发 `dimming_preview`
- `_activate_hit`：按下 `ADJUST_DIMMING_RAIL` 捕获 `_dimming_hand`
- `cancel_pointer` / `_release_footer`：释放时 `_finish_dimming_drag()` 发 `dimming_commit`
- 点击 `ADJUST_DIMMING` 按钮：本地开关滑条（不再发 `session_control_requested`）

**main.gd 接线**：菜单 attach 点 `menu.dimming_preview.connect(_preview_passthrough_level)`、`menu.dimming_commit.connect(_commit_passthrough_level)`（10851-10852）。预览/提交链路不变：`display.set_passthrough_level` + 拖动时自动退出 alpha_keep_background 虚拟背景。

### 7.3 删除清单

| 文件 | 删除内容 |
|------|------|
| `player_menu.gd` | 常量 `MR_OPACITY`/`MR_RAIL_*`/`MR_OPACITY_RAIL`/`MR_OPACITY_RESET`；信号 `passthrough_level_preview`；`_mr_*` 变量 6 个；`_finish_mr_drag`/`_set_mr_at`/`_refresh_mr`/`_draw_mr_opacity_rail`；`press/update/release/cancel` 各 `_mr_hand` 分支；`_draw_bar_shortcuts` 中 mr 分支（含强制收起）；点击分发 `MR_OPACITY`/`MR_OPACITY_RESET` 分支；`_menu_hold` mr 分支；`_close_depth_slider` 的 `close_mr` 参数 |
| `vr_passthrough_menu.gd` | 重写为仅 EXIT 面板：删 `TRACK`/`RESET` 常量、横向滑条绘制、`_set_at`/`_refresh`、`level` 变量、`level_preview`/`level_committed` 信号、`press/update/release` 拖动覆盖；面板高度 0.34→0.22 |
| `web_browser_effect_controls.gd` | 常量 `MR_OPACITY`/`MR_OPACITY_RAIL`/`MR_OPACITY_RESET`/`MR_SLIDER_X`；9 个 mr 状态变量；`mr_bounds`/`_draw_mr_rail`/`_refresh_mr`/`_in_mr_preview`/`_set_mr_at`；`_activate` 两个 MR 分支；`drag/press/finish_drag` 的 `_rail_is_mr` 分支；reveal 宽度固定 1.06（原随 mr 展开变化）；KEYBOARD/PICTURE 按钮 x 坐标重排 |
| `web_browser_window.gd` | `mr_passthrough_active`/`mr_opacity_level`/`_syncing_mr` 变量；`set_mr_state`/`_preview_mr_level`/`_commit_mr_level` |
| `web_browser_panel.gd` | 信号 `mr_level_previewed`/`mr_level_committed`；`set_mr_state` 转发函数 |
| `main.gd` | vr/browser/player 三处旧滑条信号连接（709-710、~830、917）；4 处 `set_mr_state` 推送（1030/7145/10811/12142 行）；`adjust_dimming` 循环档位分支（死代码，点击已改本地开关）；`vr_passthrough_menu.level` 两处写回；MRDIM 调试 print 与 `_mr_dbg_*` 变量；`_preview_passthrough_level` 中三处入口写回（只保留 `display.set_passthrough_level`） |
| `xr_display.gd` | 3 处 MRDIM 调试 print（281/285/296） |

未删除（保留说明）：i18n 键 `"MR opacity"`/`"Reset to 100%"` 变为未引用，保留无害；`ray_menu.gd` 的 `_passthrough_choices_*` 悬停机制本就是底栏基础设施。

### 7.4 改动后调光链路（唯一）

底栏 ADJUST_DIMMING（悬停/点击展开）→ ray 内拖动 → `dimming_preview/commit` → `main._preview/_commit_passthrough_level` → `display.set_passthrough_level` + `settings passthrough.level`。

### 7.5 验收要点

1. 底栏调光按钮常显于透视主开关左侧；禁用时悬浮提示三态正确。
2. 悬停 450ms 或单击展开纵向滑条；离开 600ms 自动收起；与透视模式弹出菜单互斥不叠加。
3. 拖动滑条现实背景亮度实时变化（1% 步进），松手持久化；重启后保持。
4. 播放器菜单、VR 头动面板、网页快捷栏**不再出现** MR 透明度滑条与重置按钮；全项目仅剩底栏一个调光入口。
5. VR 临时透视面板只剩「Disable temporary passthrough」按钮，点击正常退出。
6. Godot `--check-only` 通过：ray_menu.gd、main.gd、vr_passthrough_menu.gd、player_menu.gd、web_browser_effect_controls.gd、web_browser_window.gd、web_browser_panel.gd、xr_display.gd。
