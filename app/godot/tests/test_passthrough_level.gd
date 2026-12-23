extends SceneTree
const XrDisplayScript := preload("res://scripts/xr_display.gd")
const PlayerMenuScript := preload("res://scripts/player_menu.gd")
const WebEffectScript := preload("res://scripts/web_browser_effect_controls.gd")
const WebWindowScript := preload("res://scripts/web_browser_window.gd")
const VrPassthroughScript := preload("res://scripts/vr_passthrough_menu.gd")

var checks := 0
var failures: Array[String] = []

func _initialize() -> void: run.call_deferred()
func check(ok: bool, msg: String) -> void:
	checks += 1
	if not ok: failures.append(msg)

class TestDisplay extends XrDisplayScript:
	func supports_passthrough() -> bool: return true

func run() -> void:
	var cam := Node3D.new(); root.add_child(cam)
	var disp := TestDisplay.new()
	disp.attach_backdrop(cam)
	check(disp.dim_backdrop != null and not disp.dim_backdrop.visible, "dim backdrop starts hidden at 100%")
	disp.set_passthrough_level(0.35)
	check(disp.dim_backdrop.visible == false, "not visible before passthrough enabled")
	disp.viewport = SubViewport.new(); root.add_child(disp.viewport)
	disp.environment = Environment.new()
	disp.preview = false
	disp.applied_passthrough = true
	disp._set_background(true)
	await process_frame
	check(disp.dim_backdrop.visible, "dim backdrop visible at 35% in MR passthrough")
	var blackness: float = disp._dim_material.get_shader_parameter("blackness")
	check(disp._dim_material.shader != null and is_equal_approx(blackness, 1.0 - pow(0.35, 2.2)), "shader blackness applies perceptual gamma")
	check(is_equal_approx(pow(1.0 - blackness, 1.0 / 2.2), disp.passthrough_level), "display brightness tracks the slider")
	check(disp.mr_passthrough_active(), "mr_passthrough_active true")
	disp.set_passthrough_level(NAN)
	check(is_equal_approx(disp.passthrough_level, 0.35), "NaN ignored")
	disp.set_passthrough_level(1.5)
	check(is_equal_approx(disp.passthrough_level, 1.0), "clamped to 1.0")
	check(not disp.dim_backdrop.visible, "hidden again at 100%")
	disp.set_passthrough_level(0.0)
	check(is_equal_approx(disp._dim_material.get_shader_parameter("blackness"), 1.0), "0% gives full blackness")
	var previous_blackness := 0.0
	var max_step := 0.0
	for step in range(101):
		var level := 1.0 - float(step) / 100.0
		var current_blackness: float = disp._passthrough_blackness(level)
		max_step = maxf(max_step, absf(current_blackness - previous_blackness))
		previous_blackness = current_blackness
	check(is_equal_approx(previous_blackness, 1.0) and max_step < 0.023, "1% slider steps have no blackness jump")
	cam.free()

	var menu := PlayerMenuScript.new(); root.add_child(menu)
	menu.state_provider = func(): return menu._state
	menu._state = {"mr_passthrough_active": false, "passthrough_level": 0.6, "has_video": true, "pip_available": true}
	menu.refresh()
	var found := menu._buttons.filter(func(b): return b.target == PlayerMenuScript.MR_OPACITY)
	check(found.is_empty(), "player menu hides MR button outside MR mode")
	menu._state["mr_passthrough_active"] = true
	menu.refresh()
	found = menu._buttons.filter(func(b): return b.target == PlayerMenuScript.MR_OPACITY)
	var pip := menu._buttons.filter(func(b): return b.target == PlayerMenuScript.PIP)
	check(found.size() == 1 and pip.size() == 1 and is_equal_approx(found[0].rect.get_center().x, -0.42) and found[0].rect.get_center().x < pip[0].rect.get_center().x, "player menu shows MR button left of PIP")
	menu._activate(PlayerMenuScript.MR_OPACITY)
	check(menu._mr_open, "clicking MR button opens rail")
	menu._draw_mr_opacity_rail(Vector2(-0.42, 0.215))
	check(menu._mr_fill.get_parent() == menu and menu._mr_knob.get_parent() == menu, "player rail nodes are added to scene tree")
	check(menu._labels.has(menu._mr_label) and not menu._decorations.has(menu._mr_label), "player MR label has one cleanup owner")
	menu._mr_hand = "left"
	menu._set_mr_at(0.455)
	check(is_equal_approx(menu._mr_preview, 0.5), "rail drag updates preview to 50%")
	check(is_equal_approx(menu._mr_knob.position.y, 0.455), "knob follows drag")
	var committed: Array = []
	menu.setting_requested.connect(func(key, value): committed.append([key, value]))
	menu._finish_mr_drag()
	await process_frame
	check(committed.size() == 1 and committed[0][0] == "passthrough_level" and is_equal_approx(committed[0][1], 0.5), "release commits passthrough_level")
	menu.refresh()
	await process_frame
	check(is_instance_valid(menu._mr_label) and not menu._decorations.has(menu._mr_label), "player menu redraw after commit keeps MR label valid")
	menu.queue_free()

	var web := WebEffectScript.new()
	web.mr_visible = true
	var bounds_mr := web.reveal_bounds()
	web.mr_visible = false
	var bounds_plain := web.reveal_bounds()
	check(is_equal_approx(bounds_mr.size.x - bounds_plain.size.x, 0.15), "web reveal_bounds widens by 0.15 in MR")
	check(bounds_mr.has_point(Vector2(0.675, 0.0)), "shifted picture button stays inside reveal bounds")
	check(web.mr_bounds().has_point(Vector2(0.375, 0.28)), "web MR rail bounds cover centre")
	web.mr_open = true
	web._draw_mr_rail()
	check(web._mr_fill.get_parent() == web and web._mr_knob.get_parent() == web, "web rail nodes are added to scene tree")
	check(web._labels.has(web._mr_value_label) and not web._decorations.has(web._mr_value_label), "web MR label has one cleanup owner")
	web._set_mr_at(0.28)
	check(is_equal_approx(web._mr_preview, 0.5), "web rail drag updates preview to 50%")
	web._clear_layout()
	check(web._labels.is_empty() and web._decorations.is_empty(), "web MR layout cleanup completes without double free")
	web.free()

	var web_window := WebWindowScript.new()
	var hosted_controls := WebEffectScript.new()
	web_window.add_child(hosted_controls)
	hosted_controls._backdrop = MeshInstance3D.new()
	hosted_controls.add_child(hosted_controls._backdrop)
	web_window.effect_controls = hosted_controls
	web_window.set_mr_state(true, 0.4)
	check(web_window.mr_passthrough_active and hosted_controls.mr_visible, "MR is visible as soon as a browser window receives its initial state")
	hosted_controls.mr_open = true
	hosted_controls._draw_mr_rail()
	web_window.set_mr_state(true, 0.65)
	check(is_equal_approx(hosted_controls.mr_level, 0.65) and is_equal_approx(hosted_controls._mr_preview, 0.65), "open browser rail shares external MR changes")
	hosted_controls._draw_mr_rail()
	hosted_controls.capture_hand = "right_hand"
	var hosted_knob: Node3D = hosted_controls._mr_knob
	web_window.set_mr_state(true, 0.3)
	check(is_equal_approx(hosted_controls._mr_preview, 0.3), "MR sync during drag updates the preview value")
	check(is_instance_valid(hosted_knob) and hosted_controls._mr_knob == hosted_knob, "MR sync during drag keeps the captured rail instance")
	hosted_controls.capture_hand = ""
	web_window.free()

	var vr := VrPassthroughScript.new(); root.add_child(vr)
	await process_frame
	check(vr._labels.has(vr._label_node) and not vr._decorations.has(vr._label_node), "temporary MR label has one cleanup owner")
	vr._set_at(0.02)
	check(is_equal_approx(vr.level, 0.5), "vr temporary passthrough slider maps x to 50%")
	check(is_equal_approx(vr._knob.position.x, 0.02), "vr knob follows drag")
	vr._activate(VrPassthroughScript.RESET)
	check(is_equal_approx(vr.level, 1.0), "vr reset restores 100%")
	vr.refresh()
	await process_frame
	check(is_instance_valid(vr._label_node) and not vr._decorations.has(vr._label_node), "temporary MR redraw keeps label valid")
	vr.queue_free()

	print("test_passthrough_level: ", checks - failures.size(), "/", checks, " passed. ", failures)
	quit(0 if failures.is_empty() else 1)
