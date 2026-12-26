@tool
extends Node
## Redirects legacy res:// paths from recovered binary scenes (.res/.scn) that store
## path-only dependencies without UIDs to their native converted resources.

class LegacyPathLoader extends ResourceFormatLoader:
	var _map: Dictionary

	func _init(path_map: Dictionary) -> void:
		_map = path_map

	func _get_recognized_extensions() -> PackedStringArray:
		return ["png", "jpg", "jpeg", "webp", "ogg", "wav", "glb"]

	func _get_resource_type(path: String) -> String:
		if path not in _map:
			return ""
		return "PackedScene" if String(_map[path]).ends_with(".scn") else "Resource"

	func _handles_type(_typename: StringName) -> bool:
		return true

	func _load(path: String, _original_path: String, _use_sub_threads: bool, cache_mode: int) -> Variant:
		if path not in _map:
			return ERR_FILE_NOT_FOUND
		return ResourceLoader.load(String(_map[path]), "", cache_mode)

const EDITOR_MAP_PATH := "res://../../tools/recovery/recovered_asset_map.json"
const RUNTIME_MAP_PATH := "res://data/recovered_asset_map.json"

static var _registered := false

static func ensure_registered() -> void:
	if _registered:
		return
	var map_path := RUNTIME_MAP_PATH if FileAccess.file_exists(RUNTIME_MAP_PATH) else EDITOR_MAP_PATH
	if not FileAccess.file_exists(map_path):
		push_error("[RecoveredAssetRedirect] map not found: %s — 所有引用 .png/.jpg/.ogg 的场景贴图/音频将丢失，请检查 export_presets.cfg 的 include_filter 是否包含 data/recovered_asset_map.json" % RUNTIME_MAP_PATH)
		return
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(map_path))
	if parsed is Dictionary:
		ResourceLoader.add_resource_format_loader(LegacyPathLoader.new(parsed), true)
		_registered = true
		print("[RecoveredAssetRedirect] loaded %d mappings from %s" % [parsed.size(), map_path])
	else:
		push_error("[RecoveredAssetRedirect] map is not a Dictionary: %s" % map_path)

func _enter_tree() -> void:
	ensure_registered()
