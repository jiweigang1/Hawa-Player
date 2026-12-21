#!/usr/bin/env python3
"""Migrate project code, scenes and configs from orphan res:// paths to converted native resources."""
from __future__ import annotations

import argparse
import json
import re
from pathlib import Path

TEXT_EXTS = {".gd", ".tscn", ".tres", ".json", ".cfg", ".godot", ".po"}

DYNAMIC_REPLACEMENTS = [
    ("scripts/atmosphere/atmosphere_catalog.gd", '"res://assets/audio/%s.ogg"', '"res://assets/audio/%s.res"'),
    ("scripts/background_audio_catalog.gd", '"res://assets/audio/%s.ogg"', '"res://assets/audio/%s.res"'),
    ("scripts/book_wand.gd", '"res://assets/wands/%s.png"', '"res://assets/wands/%s.res"'),
    ("scripts/environments/cinema_blueprint.gd", '"model": "cinema.glb"', '"model": "cinema.scn"'),
    ("environments/grand_cinema/manifest.json", '"model": "cinema.glb"', '"model": "cinema.scn"'),
    ("environments/scope_cinema/manifest.json", '"model": "cinema.glb"', '"model": "cinema.scn"'),
    ("environments/studio_cinema/manifest.json", '"model": "cinema.glb"', '"model": "cinema.scn"'),
    ("environments/vhs_cinema/manifest.json", '"model": "cinema.glb"', '"model": "cinema.scn"'),
    ("scripts/environments/cinema_environment.gd", '"cinema.glb"', '"cinema.scn"'),
    ("scripts/environments/cinema_environment.gd", '"cinema_light.jpg"', '"cinema_light.res"'),
    ("scripts/environments/cinema_environment.gd", '"cinema_light_off.jpg"', '"cinema_light_off.res"'),
    ("scripts/environments/cinema_environment.gd", '"cinema_screen_light.jpg"', '"cinema_screen_light.res"'),
    ("scripts/environments/cinema_halls.gd", '"cinema.glb"', '"cinema.scn"'),
    ("scripts/environments/cinema_halls.gd", '"cinema_light.jpg"', '"cinema_light.res"'),
    ("scripts/environments/cinema_halls.gd", '"cinema_light_off.jpg"', '"cinema_light_off.res"'),
    ("scripts/environments/cinema_chart_art.gd", '"res://backgrounds/previews/halls/%s.jpg"', '"res://backgrounds/previews/halls/%s.res"'),
    ("scripts/environments/cinema_environment.gd", '"drama.png" if wall_art == 1 else "sci_fi.png"', '"drama.res" if wall_art == 1 else "sci_fi.res"'),
    ("tests/test_cinema_build_gate.gd", 'cinema_seat_albedo.jpg', 'cinema_seat_albedo.res'),
    ("tests/test_cinema_build_gate.gd", 'cinema_%s.jpg', 'cinema_%s.res'),
    ("tests/test_cinema_build_gate.gd", 'cinema_velvet_black.jpg', 'cinema_velvet_black.res'),
    ("tests/test_cinema_build_gate.gd", '"drama.png" if art == 1 else "sci_fi.png"', '"drama.res" if art == 1 else "sci_fi.res"'),
    (
        "scripts/scenery_menu.gd",
        'var preview_path: String="res://environments/"+id+"/preview.jpg" if id in ["private_beach","christmas_cabin"] else "res://backgrounds/previews/"+id+".jpg"',
        'var preview_base: String = "res://environments/" + id + "/preview" if id in ["private_beach","christmas_cabin"] else "res://backgrounds/previews/" + id\n\tvar preview_path: String = preview_base + ".res" if ResourceLoader.exists(preview_base + ".res") else preview_base + ".jpg"',
    ),
    ("scripts/scenery_menu.gd", '"res://environments/magic_cottage/skins/%s/preview.jpg"', '"res://environments/magic_cottage/skins/%s/preview.res"'),
    ("environments/magic_cottage/workshop.gd", '"res://environments/magic_cottage/skins/%s/preview.jpg"', '"res://environments/magic_cottage/skins/%s/preview.res"'),
    ("environments/magic_cottage/ambience/room_audio.gd", '"res://environments/magic_cottage/ambience/%s.ogg"', '"res://environments/magic_cottage/ambience/%s.res"'),
    ("environments/magic_cottage/spell_audio.gd", '"res://environments/magic_cottage/sounds/%s.wav"', '"res://environments/magic_cottage/sounds/%s.res"'),
    ("scripts/pico_controller_model.gd", '"res://models/controllers/pico/%s-%s.glb"', '"res://models/controllers/pico/%s-%s.scn"'),
    ("scripts/environments/private_beach_environment.gd", '"sparkler-fizz.wav"', '"sparkler-fizz.res"'),
    ("scripts/environments/private_beach_environment.gd", '"candle-pop-0.wav","candle-pop-1.wav","candle-pop-2.wav","candle-pop-3.wav"', '"candle-pop-0.res","candle-pop-1.res","candle-pop-2.res","candle-pop-3.res"'),
    ("scripts/environments/private_beach_environment.gd", '"sea-monster-roar.wav"', '"sea-monster-roar.res"'),
]

SCN_LOADER_ANCHOR = "	if not manifest_error.is_empty(): return {\"error\": manifest_error}\n"
SCN_LOADER_BRANCH = """\tif model_path.ends_with(".scn"):
\t\tvar scn_packed := ResourceLoader.load(model_path, "PackedScene") as PackedScene
\t\tif scn_packed == null:
\t\t\treturn {"error": "Cinema scene could not be loaded: " + model_path}
\t\tvar scn_scene := scn_packed.instantiate() as Node3D
\t\tif scn_scene == null:
\t\t\treturn {"error": "Cinema scene root is not Node3D"}
\t\tvar scn_errors := _validate_hall(scn_scene, manifest)
\t\tif not scn_errors.is_empty():
\t\t\tscn_scene.free()
\t\t\treturn {"error": "Cinema validation failed", "issues": scn_errors}
\t\tvar scn_meshes := _mesh_stats(scn_scene)
\t\treturn {"scene": scn_scene, "stats": scn_meshes, "load_ms": Time.get_ticks_msec() - started}
"""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path(__file__).resolve().parents[2])
    args = parser.parse_args()
    workspace = args.workspace.resolve()
    godot = workspace / "app" / "godot"

    path_map: dict[str, str] = json.loads(
        (workspace / "tools" / "recovery" / "recovered_asset_map.json").read_text(encoding="utf-8")
    )
    # Longest first so path prefixes never partially match.
    ordered = sorted(path_map.items(), key=lambda kv: len(kv[0]), reverse=True)

    changed_files = 0
    for path in sorted(godot.rglob("*")):
        if not path.is_file() or ".godot" in path.parts:
            continue
        if path.suffix.lower() not in TEXT_EXTS:
            continue
        text = path.read_text(encoding="utf-8")
        new_text = text
        for old, new in ordered:
            new_text = new_text.replace(old, new)
        if new_text != text:
            path.write_text(new_text, encoding="utf-8")
            changed_files += 1

    missing_rules = []
    for rel, old, new in DYNAMIC_REPLACEMENTS:
        path = godot / rel
        text = path.read_text(encoding="utf-8")
        if old not in text:
            if new not in text:
                missing_rules.append(f"{rel}: {old}")
            continue
        path.write_text(text.replace(old, new), encoding="utf-8")
        changed_files += 1

    loader_path = godot / "scripts/environments/cinema_loader.gd"
    loader_text = loader_path.read_text(encoding="utf-8")
    if 'model_path.ends_with(".scn")' not in loader_text:
        if SCN_LOADER_ANCHOR not in loader_text:
            missing_rules.append("cinema_loader.gd: started anchor")
        else:
            loader_text = loader_text.replace(SCN_LOADER_ANCHOR, SCN_LOADER_ANCHOR + SCN_LOADER_BRANCH, 1)
            loader_path.write_text(loader_text, encoding="utf-8")
            changed_files += 1

    removed_imports = 0
    for old_res, _new_res in ordered:
        old_rel = old_res.removeprefix("res://")
        if old_rel.startswith("build/"):
            continue
        imp = godot / (old_rel + ".import")
        if imp.is_file():
            imp.unlink()
            removed_imports += 1

    # Audit remaining references to old res:// paths or orphan basenames in text files.
    orphan_basenames = {
        Path(old).name: new
        for old, new in ordered
        if not old.startswith("res://build/")
    }
    leftovers = []
    for path in sorted(godot.rglob("*")):
        if not path.is_file() or ".godot" in path.parts or path.suffix.lower() not in TEXT_EXTS:
            continue
        text = path.read_text(encoding="utf-8")
        for old, new in ordered:
            if old in text:
                leftovers.append((path.relative_to(godot).as_posix(), old, new))
        for line_no, line in enumerate(text.splitlines(), 1):
            for base in orphan_basenames:
                if base in line and ("res://" in line or '".' in line or "path_join" in line or "Halls.path" in line):
                    leftovers.append((f"{path.relative_to(godot).as_posix()}:{line_no}", base, line.strip()[:120]))

    print(f"Updated references in ~{changed_files} file writes; removed {removed_imports} orphan .import files.")
    if missing_rules:
        print("WARNING: dynamic rules did not match:")
        for item in missing_rules:
            print("  ", item)
    if leftovers:
        print("Remaining references to review:")
        seen = set()
        for loc, key, detail in leftovers:
            k = (loc.split(":")[0], key)
            if k in seen:
                continue
            seen.add(k)
            print(f"  {loc} -> {key} | {detail}")
    else:
        print("Audit clean: no remaining references to orphan res:// paths.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
