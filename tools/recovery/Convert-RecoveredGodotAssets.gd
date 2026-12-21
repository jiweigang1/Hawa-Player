extends SceneTree
## Converts archived official-APK Godot orphan payloads into first-class project resources.
## Usage: Godot --headless --xr-mode off --path app/godot --script ../../tools/recovery/Convert-RecoveredGodotAssets.gd -- --jobs <jobs.json>

func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var jobs_path := ""
	for i in args.size():
		if args[i] == "--jobs" and i + 1 < args.size():
			jobs_path = args[i + 1]
	if jobs_path.is_empty() or not FileAccess.file_exists(jobs_path):
		push_error("Missing --jobs <path>")
		quit(2)
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(jobs_path))
	if not parsed is Dictionary or not parsed.has("jobs"):
		push_error("Invalid jobs file: " + jobs_path)
		quit(2)
		return
	var results: Array = []
	var failed := 0
	for job: Dictionary in parsed.jobs:
		var payload: String = job.payload_abs
		var target: String = job.target_abs
		var res_type: String = job.type
		DirAccess.make_dir_recursive_absolute(target.get_base_dir())
		var err := OK
		if res_type != "PackedScene":
			var stream: Resource = ResourceLoader.load(payload)
			if stream == null:
				err = ERR_CANT_OPEN
			else:
				err = ResourceSaver.save(stream, target)
		else:
			err = DirAccess.copy_absolute(payload, target)
		if err == OK:
			var uid_file := FileAccess.open(target + ".uid", FileAccess.WRITE)
			if uid_file == null:
				err = FileAccess.get_open_error()
			else:
				uid_file.store_string(str(job.uid) + "\n")
				uid_file.close()
		if err != OK:
			failed += 1
			push_error("Failed to convert %s -> %s (err=%d)" % [job.source, target, err])
		results.append({"source": job.source, "target": job.target, "error": err})
	var out_path: String = parsed.get("results_abs", "")
	if not out_path.is_empty():
		var out := FileAccess.open(out_path, FileAccess.WRITE)
		out.store_string(JSON.stringify({"results": results}, "\t"))
		out.close()
	print("Converted %d Godot resources (%d failed)." % [results.size() - failed, failed])
	quit(1 if failed > 0 else 0)
