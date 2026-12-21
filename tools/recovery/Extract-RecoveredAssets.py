#!/usr/bin/env python3
"""One-time migration: archive recovered Godot orphan imports from the official APK
and record SHA-256 manifests for all local private runtime assets.

This tool is NOT part of the daily build. Daily builds verify local files through
tools/Prepare-RecoveredAssets.ps1 against recovered-assets.manifest.json.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import zipfile
from pathlib import Path

TEXTURE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".bmp", ".tga"}
MODEL_EXTS = {".glb", ".gltf"}
OGG_EXTS = {".ogg"}
WAV_EXTS = {".wav"}

LOCAL_ASSET_GLOBS = [
    "android/player-plugin/src/main/jniLibs/arm64-v8a/*.so",
    "android/player-plugin/src/main/assets/depth-mnn/*",
    "android/player-plugin/src/main/assets/rvm-mnn/*",
    "models/narration/**/*",
    "models/listening/**/*",
    "models/comic-ocr/**/*",
    "models/text-protection/**/*",
    "build/object-scan/production/*",
    "build/web-video/yt-dlp.zip",
]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_remap(raw: bytes) -> dict[str, str]:
    text = raw.decode("utf-8", errors="replace").replace("\x00", "")
    result: dict[str, str] = {}
    for key in ("importer", "type", "uid", "path", "path.etc2", "path.astc", "path.s3tc"):
        m = re.search(rf'^{re.escape(key)}="([^"]+)"', text, re.MULTILINE)
        if m:
            result[key] = m.group(1)
    return result


def target_for(rel: str, remap: dict[str, str]) -> str:
    p = Path(rel)
    ext = p.suffix.lower()
    if ext in TEXTURE_EXTS:
        new_ext = ".res"
    elif ext in MODEL_EXTS:
        new_ext = ".scn"
    elif ext in OGG_EXTS or ext in WAV_EXTS:
        new_ext = ".res"
    else:
        raise ValueError(f"Unsupported recovered source extension: {rel}")
    candidate = p.with_suffix(new_ext).as_posix()
    if (Path(__file__).resolve().parents[2] / "app/godot" / candidate).exists() and (Path(__file__).resolve().parents[2] / "app/godot" / rel).suffix.lower() != ext:
        return p.with_name(p.stem + "_atlas").with_suffix(new_ext).as_posix()
    return candidate


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=Path(__file__).resolve().parents[2])
    parser.add_argument("--apk", type=Path, default=None)
    args = parser.parse_args()

    workspace = args.workspace.resolve()
    godot = workspace / "app" / "godot"
    apk = args.apk or (workspace / "build" / "device-apk" / "Thru3D-QUEST-0.20.5-official.apk")
    if not apk.is_file():
        raise SystemExit(f"Official APK not found: {apk}")

    archive_root = workspace / "vendor" / "recovered" / "godot"
    archive_root.mkdir(parents=True, exist_ok=True)

    orphans: list[dict] = []
    seen_targets: dict[str, str] = {}

    with zipfile.ZipFile(apk) as zf:
        names = set(zf.namelist())
        for entry in sorted(names):
            if not (entry.startswith("assets/") and entry.endswith(".import")):
                continue
            rel = entry[len("assets/") : -len(".import")]
            if (godot / rel).exists():
                continue
            imp_bytes = zf.read(entry)
            remap = parse_remap(imp_bytes)
            dest_res = remap.get("path") or remap.get("path.etc2") or remap.get("path.astc") or remap.get("path.s3tc")
            if not dest_res or not remap.get("uid"):
                raise SystemExit(f"Incomplete remap metadata in {entry}: {remap}")
            dest_rel = dest_res.removeprefix("res://")
            payload_entry = "assets/" + dest_rel
            if payload_entry not in names:
                raise SystemExit(f"Missing payload {payload_entry} for {entry}")
            payload_bytes = zf.read(payload_entry)

            target_rel = target_for(rel, remap)
            if target_rel in seen_targets:
                raise SystemExit(f"Target collision: {rel} and {seen_targets[target_rel]} -> {target_rel}")
            seen_targets[target_rel] = rel

            imp_archive = archive_root / (rel + ".import")
            imp_archive.parent.mkdir(parents=True, exist_ok=True)
            imp_archive.write_bytes(imp_bytes)

            payload_archive = archive_root / dest_rel
            payload_archive.parent.mkdir(parents=True, exist_ok=True)
            payload_archive.write_bytes(payload_bytes)

            orphans.append({
                "source": rel,
                "import_archive": imp_archive.relative_to(workspace).as_posix(),
                "payload_archive": payload_archive.relative_to(workspace).as_posix(),
                "importer": remap.get("importer", ""),
                "type": remap["type"],
                "uid": remap["uid"],
                "target": target_rel,
                "bytes": len(payload_bytes),
                "sha256": sha256_bytes(payload_bytes),
            })

    local_assets: list[dict] = []
    for pattern in LOCAL_ASSET_GLOBS:
        for path in sorted(workspace.glob(pattern)):
            if path.is_file():
                local_assets.append({
                    "path": path.relative_to(workspace).as_posix(),
                    "bytes": path.stat().st_size,
                    "sha256": sha256_file(path),
                })

    manifest = {
        "schema_version": 1,
        "source_apk": apk.name,
        "godot_orphans": orphans,
        "local_assets": local_assets,
    }
    out_path = workspace / "tools" / "recovery" / "recovered-assets.manifest.json"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    skipped_build = [o["source"] for o in orphans if o["source"].startswith("build/")]
    print(f"Archived {len(orphans)} Godot orphan resources ({len(skipped_build)} under build/) -> {archive_root}")
    print(f"Recorded {len(local_assets)} local native/model assets.")
    print(f"Manifest written: {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
