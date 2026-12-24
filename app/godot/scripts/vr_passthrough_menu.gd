extends "res://scripts/ray_menu.gd"
## Temporary-passthrough control shown while the player menu is hidden in VR180/360 playback.

signal exit_requested
signal level_preview(value: float)
signal level_committed(value: float)

const EXIT := 1
const TRACK := 998100
const RESET := 998101
const TRACK_LEFT := -0.13
const TRACK_WIDTH := 0.30
const TRACK_Y := -0.04
const OFFSET := Vector3(0, -0.38, -1.2)

var level := 1.0
var _hand := ""
var _knob: MeshInstance3D
var _fill: MeshInstance3D
var _label_node: Label3D

func _ready() -> void:
	super._ready()
	refresh()

func _draw() -> void:
	_clear_layout()
	_backdrop.visible = false
	set_scene_overlay(true)
	var panel := _quad(Vector2(0.52, 0.34), Vector3(0.0, -0.04, -0.01), Color(UiTheme.color("panel"), 0.96), 0)
	panel.material_override.set_shader_parameter("corner_radius", 0.05)
	add_child(panel); _decorations.append(panel); _block_rays(panel, panel.mesh.size, 0.04)
	_label(I18n.t("Temporary passthrough"), Vector3(0.0, 0.09, 0.005), 20)
	# MR opacity 标签 + 重置按钮（恢复 100% 透视）。
	_label(I18n.t("MR opacity"), Vector3(-0.06, 0.035, 0.005), 15)
	_round(RESET, "refresh", Vector2(0.20, 0.035), 0.05, true, false, I18n.t("Reset to 100%"))
	_text_button(EXIT, I18n.t("Disable temporary passthrough"), Vector2(0.0, -0.15), Vector2(0.44, 0.07))
	# 横向调光滑条：透明命中按钮 + 轨道槽 + 填充 + 旋钮 + 百分比标签，结构与播放器菜单一致。
	_button(TRACK, "", Vector2(0.0, TRACK_Y), Vector2(0.36, 0.07), true)
	var track := _quad(Vector2(TRACK_WIDTH, 0.008), Vector3(0.0, TRACK_Y, 0.012), UiTheme.color("track"), 14)
	add_child(track); _decorations.append(track)
	_fill = _quad(Vector2(TRACK_WIDTH, 0.008), Vector3(TRACK_LEFT, TRACK_Y, 0.013), ACCENT, 15)
	add_child(_fill); _decorations.append(_fill)
	_knob = _quad(Vector2.ONE * 0.028, Vector3(TRACK_LEFT, TRACK_Y, 0.015), UiTheme.color("knob"), 17)
	_style_slider_marker(_knob)
	_knob.material_override.set_shader_parameter("corner_radius", 0.014)
	add_child(_knob); _decorations.append(_knob)
	_label_node = _label("", Vector3(0.21, TRACK_Y, 0.015), 16)
	_refresh()

func _refresh() -> void:
	if _knob == null or not is_instance_valid(_knob): return
	var fill_w := TRACK_WIDTH * level
	_knob.position.x = TRACK_LEFT + fill_w
	_fill.mesh.size = Vector2(maxf(0.001, fill_w), 0.008)
	_fill.position.x = TRACK_LEFT + fill_w * 0.5
	_fill.material_override.set_shader_parameter("surface_size", _fill.mesh.size)
	_label_node.text = "%d%%" % roundi(level * 100.0)

## 拖动预览：按 5% 步进吸附，仅发预览信号不落盘；松手由 release_pointer 提交。
func _set_at(x: float) -> void:
	level = snappedf(clampf((x - TRACK_LEFT) / TRACK_WIDTH, 0.0, 1.0), 0.05)
	_refresh()
	level_preview.emit(level)

func _activate(target: int) -> void:
	if target == EXIT: exit_requested.emit()
	elif target == RESET:
		level = 1.0
		_refresh()
		level_committed.emit(1.0)

func press_pointer(hand: String, origin: Vector3, direction: Vector3, tracked: bool) -> bool:
	if not visible: return false
	var hit: Variant = project_pointer(origin, direction, Transform3D.IDENTITY, true)
	if hit != null and int(hit.get("target", -1)) == TRACK:
		_hand = hand
		_set_at(float(hit.point.x))
		return true
	return super.press_pointer(hand, origin, direction, tracked)

func update_pointer(hand: String, origin: Vector3, direction: Vector3, _tracked: bool) -> void:
	if _hand == hand and absf(direction.z) > 0.0001:
		var t := -origin.z / direction.z
		if t > 0.0: _set_at(origin.x + direction.x * t)

func release_pointer(hand: String) -> void:
	if _hand == hand:
		_hand = ""
		level_committed.emit(level)

func cancel_pointer(hand: String) -> void:
	if _hand == hand: _hand = ""
	super.cancel_pointer(hand)

func follow_head(head: Transform3D) -> void:
	global_transform = head * Transform3D(Basis.IDENTITY, OFFSET)

func has_pointer_capture() -> bool: return not _hand.is_empty()
func grab_hit(origin: Vector3, direction: Vector3) -> Dictionary: return ray_hit(origin, direction)
func composition_root() -> Node3D: return self
func composition_visible() -> bool: return visible
