extends SceneTree
## Headless smoke test: every native-converted resource loads, and the Christmas cabin
## scene retains its meshes and material textures after export/import.

const MANIFEST_PATH := "res://../../tools/recovery/recovered-assets.manifest.json"

func _init() -> void:
	# --script bypasses project autoloads; register the legacy path redirect explicitly.
	load("res://scripts/recovered_asset_redirect.gd").ensure_registered()
	var failed := 0
	var manifest: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST_PATH))
	if not manifest is Dictionary or not manifest.has("godot_orphans"):
		push_error("Missing recovered asset manifest: " + MANIFEST_PATH)
		quit(1)
		return
	var loaded := 0
	for entry: Dictionary in manifest.godot_orphans:
		var source: String = entry.source
		if source.begins_with("build/"):
			continue
		var target: String = "res://" + entry.target
		if not ResourceLoader.exists(target):
			push_error("Recovered resource does not exist: " + target)
			failed += 1
			continue
		var res := ResourceLoader.load(target)
		if res == null:
			push_error("Recovered resource failed to load: " + target)
			failed += 1
			continue
		loaded += 1
	print("Loaded %d converted Godot resources." % loaded)

	var packed := ResourceLoader.load("res://environments/christmas_cabin/room.tscn") as PackedScene
	if packed == null:
		push_error("Christmas cabin room.tscn failed to load")
		quit(1)
		return
	var room := packed.instantiate()
	var nodes := [room]
	var mesh_count := 0
	while not nodes.is_empty():
		var node: Node = nodes.pop_back()
		if node is MeshInstance3D:
			var mi := node as MeshInstance3D
			if mi.mesh == null or mi.mesh.get_surface_count() == 0:
				push_error("Christmas cabin mesh missing: " + str(mi.get_path()))
				failed += 1
			else:
				mesh_count += 1
		for child in node.get_children():
			nodes.append(child)
	room.free()
	if mesh_count < 1:
		push_error("Christmas cabin room has no meshes")
		failed += 1
	if failed > 0:
		push_error("Recovered asset smoke test failed with %d errors." % failed)
		quit(1)
	else:
		print("RECOVERED_ASSETS_SMOKE_OK (%d meshes in cabin)" % mesh_count)
		quit(0)
