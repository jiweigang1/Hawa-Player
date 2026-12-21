#!/usr/bin/env python3
"""Run Godot headless conversion of recovered orphan assets and record target hashes + path map."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
from pathlib import Path


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--godot", default=os.environ.get("GODOT_EXE", r"D:\Software\Godot\4.7.2\Godot_v4.7.2-stable_win64_console.exe"))
    args = parser.parse_args()

    workspace = args.workspace.resolve()
    godot_project = workspace / "app" / "godot"
    manifest_path = workspace / "tools" / "recovery" / "recovered-assets.manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    tmp_dir = workspace / "build" / "tmp_recovery"
    tmp_dir.mkdir(parents=True, exist_ok=True)
    jobs_path = tmp_dir / "convert_jobs.json"
    results_path = tmp_dir / "convert_results.json"

    active_entries = []
    jobs = []
    for entry in manifest["godot_orphans"]:
        if entry["source"].startswith("build/"):
            continue
        active_entries.append(entry)
        jobs.append({
            "source": entry["source"],
            "target": entry["target"],
            "type": entry["type"],
            "uid": entry["uid"],
            "payload_abs": str((workspace / entry["payload_archive"]).resolve()),
            "target_abs": str((godot_project / entry["target"]).resolve()),
        })

    jobs_path.write_text(json.dumps({
        "results_abs": str(results_path.resolve()),
        "jobs": jobs,
    }, ensure_ascii=False, indent=2), encoding="utf-8")

    gd_script = workspace / "tools" / "recovery" / "Convert-RecoveredGodotAssets.gd"
    cmd = [
        args.godot, "--headless", "--xr-mode", "off",
        "--path", str(godot_project),
        "--script", str(gd_script),
        "--", "--jobs", str(jobs_path),
    ]
    proc = subprocess.run(cmd, cwd=str(workspace), capture_output=True, text=True, encoding="utf-8", errors="replace")
    print(proc.stdout[-4000:])
    if proc.returncode != 0:
        print(proc.stderr[-4000:])
        raise SystemExit(f"Godot conversion failed with exit code {proc.returncode}")

    path_map = {}
    for entry in active_entries:
        target_path = godot_project / entry["target"]
        if not target_path.is_file():
            raise SystemExit(f"Expected converted file missing: {target_path}")
        stale_ctex = target_path.with_suffix(".ctex")
        if stale_ctex.is_file() and stale_ctex != target_path:
            stale_ctex.unlink()
            stale_ctex.with_suffix(stale_ctex.suffix + ".uid").unlink(missing_ok=True)
        entry["target_bytes"] = target_path.stat().st_size
        entry["target_sha256"] = sha256_file(target_path)
        path_map["res://" + entry["source"]] = "res://" + entry["target"]

    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    map_path = workspace / "tools" / "recovery" / "recovered_asset_map.json"
    map_path.write_text(json.dumps(path_map, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    (godot_project / "data" / "recovered_asset_map.json").write_text(json.dumps(path_map, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"Recorded target hashes for {len(active_entries)} resources and wrote {map_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
