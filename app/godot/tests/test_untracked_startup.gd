extends SceneTree
## Positional tracking disabled (3DoF) or unavailable: startup must still finish, menus must face
## the viewer's orientation, and XR initialization must pick smaller reference spaces.
const XrDisplay := preload("res://scripts/xr_display.gd")
const StartupLogo := preload("res://scripts/startup_logo.gd")

var failures: Array[String] = []
var checks := 0

class UntrackedDisplay extends XrDisplay:
	var mode := HeadTrackingMode.ROTATION_ONLY
	func configure(_v: Viewport, _e: Environment, _i: XRInterface, _d: bool) -> bool:
		preview = false
		return true
	func head_tracking_mode() -> int: return mode

class UntrackedMain extends "res://scripts/main.gd":
	var focused := false
	var position_tracked := false
	func _input_focused() -> bool: return focused
	func _head_tracked() -> bool: return position_tracked

func _initialize() -> void: _run.call_deferred()

func check(ok: bool, message: String) -> void:
	checks += 1
	if not ok: failures.append(message)

func _run() -> void:
	_test_display_modes()
	await _test_untracked_main_pose_and_menu()
	await _test_startup_logo_timeout()
	_test_reference_space_candidates()
	for failure in failures: push_error(failure)
	print("Untracked startup: %d checks, %d failures" % [checks, failures.size()])
	quit(0 if failures.is_empty() else 1)

func _test_display_modes() -> void:
	var display := XrDisplay.new()
	check(display.head_tracking_mode() == XrDisplay.HeadTrackingMode.FULL_6DOF, "Desktop preview reports full tracking")
	display.preview = false
	display.xr = null
	check(display.head_tracking_mode() == XrDisplay.HeadTrackingMode.NONE, "Uninitialized XR reports no tracking")

func _test_untracked_main_pose_and_menu() -> void:
	var viewport := SubViewport.new()
	viewport.size = Vector2i(1280, 800)
	viewport.own_world_3d = true
	root.add_child(viewport)
	var main := UntrackedMain.new()
	main.display = UntrackedDisplay.new()
	main.display.preview = false
	viewport.add_child(main)
	main.set_process(false)
	main.video.set_process(false)
	main.photo.set_process(false)
	main.report_timer.stop()
	main.xr_camera.rotation = Vector3(0.0, 0.8, 0.0)
	main.xr_camera.position = Vector3(0.0, 1.2, 0.0)

	check(main._head_pose() == null, "Without focus and position tracking the head pose stays unavailable")

	main.focused = false
	main.display.mode = XrDisplay.HeadTrackingMode.NONE
	check(main._head_pose() == null, "Unfocused session without orientation stays unavailable")

	main.focused = true
	main.display.mode = XrDisplay.HeadTrackingMode.ROTATION_ONLY
	var pose: Variant = main._head_pose()
	check(pose is Transform3D, "3DoF orientation yields a head pose without 6DoF position data")
	if pose is Transform3D:
		check(absf(pose.basis.z.dot(Vector3(sin(0.8), 0, cos(0.8)))) > 0.99, "3DoF head pose preserves camera yaw")
		main._place_menu_at_view(main.recent_menu, true)
		var head: Transform3D = main._head_pose()
		var to_menu: Vector3 = main.recent_menu.global_position - head.origin
		check(to_menu.length() > 0.5 and to_menu.normalized().dot(-head.basis.z) > 0.9,
			"Menu is placed in front of the 3DoF gaze heading")
		var ray: Variant = main._head_ray()
		check(ray is Array and (ray[1] as Vector3).dot(-head.basis.z) > 0.99, "Head gaze ray works in 3DoF mode")

	viewport.queue_free()
	await process_frame

func _test_startup_logo_timeout() -> void:
	var viewport := SubViewport.new()
	root.add_child(viewport)
	var logo := StartupLogo.new()
	logo.set_process(false)
	var finished := [false]
	logo.ready_to_present = func(): return false
	logo.finished.connect(func(): finished[0] = true)
	viewport.add_child(logo)
	for i in 19:
		logo._process(0.1)
	check(not finished[0] and logo.wait_elapsed < StartupLogo.MAX_WAIT_SECONDS,
		"Startup logo waits during the grace period")
	logo._process(0.1)
	check(not finished[0] and logo.elapsed > 0.0, "Startup logo starts its hold-and-fade once the wait times out")
	for i in 16:
		logo._process(0.1)
	check(finished[0] and not logo.visible, "Startup logo finishes after the maximum wait without tracking")
	viewport.queue_free()
	await process_frame

func _test_reference_space_candidates() -> void:
	check(XrDisplay._reference_space_candidates(2) == [3, 1, 0], "STAGE falls back through LOCAL_FLOOR, LOCAL, VIEW")
	check(XrDisplay._reference_space_candidates(3) == [1, 0], "LOCAL_FLOOR falls back through LOCAL and VIEW")
	check(XrDisplay._reference_space_candidates(1) == [0], "LOCAL only falls back to VIEW")
	check(XrDisplay._reference_space_candidates(0) == [], "VIEW has no smaller fallback")
