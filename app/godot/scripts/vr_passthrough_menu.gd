extends "res://scripts/ray_menu.gd"
## Temporary-passthrough control shown while the player menu is hidden in VR180/360 playback.
## MR dimming now lives on the global footer (Adjust dimming rail); this panel only offers exit.

signal exit_requested

const EXIT := 1
const OFFSET := Vector3(0, -0.38, -1.2)

func _ready() -> void:
	super._ready()
	refresh()

func _draw() -> void:
	_clear_layout()
	_backdrop.visible = false
	set_scene_overlay(true)
	var panel := _quad(Vector2(0.52, 0.22), Vector3(0.0, -0.04, -0.01), Color(UiTheme.color("panel"), 0.96), 0)
	panel.material_override.set_shader_parameter("corner_radius", 0.05)
	add_child(panel); _decorations.append(panel); _block_rays(panel, panel.mesh.size, 0.04)
	_label(I18n.t("Temporary passthrough"), Vector3(0.0, 0.03, 0.005), 20)
	_text_button(EXIT, I18n.t("Disable temporary passthrough"), Vector2(0.0, -0.08), Vector2(0.44, 0.07))

func _activate(target: int) -> void:
	if target == EXIT: exit_requested.emit()

func follow_head(head: Transform3D) -> void:
	global_transform = head * Transform3D(Basis.IDENTITY, OFFSET)

func has_pointer_capture() -> bool: return false
func grab_hit(origin: Vector3, direction: Vector3) -> Dictionary: return ray_hit(origin, direction)
func composition_root() -> Node3D: return self
func composition_visible() -> bool: return visible
