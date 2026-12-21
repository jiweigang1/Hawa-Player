#!/usr/bin/env python3
"""Post-process a Godot Quest debug APK with recovered binary-only assets.

Public source strips original .glb/.png/.webp/.ogg files, so Godot's exporter skips
their orphaned .import / .godot/imported entries and may strip christmas_cabin/room.scn.
This tool restores those entries from the user's official backup APK, injects a freshly
scanned uid_cache.bin, stores startup-critical binaries uncompressed (ZIP_STORED) to avoid
cold-first-launch streaming short reads, and verifies UID coverage.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import struct
import zipfile
from pathlib import Path

ROOM_REL = ".godot/exported/133200997/export-1466362102ff626c1fb575cba2a955b0-room.scn"
GIFTS_REL = "assets/environments/christmas_cabin/gifts.scn"
UID_CACHE_ENTRY = "assets/.godot/uid_cache.bin"
STORED_ENTRIES = {"assets/" + ROOM_REL, UID_CACHE_ENTRY}
UID_ALPHABET = "abcdefghijklmnopqrstuvwxyz012345678"


def uid_text_to_id(text: str) -> int | None:
    if not text.startswith("uid://") or text == "uid://<invalid>":
        return None
    value = 0
    for ch in text[6:]:
        if "a" <= ch <= "z":
            digit = ord(ch) - ord("a")
        elif "0" <= ch <= "8":
            digit = ord(ch) - ord("0") + 26
        else:
            return None
        value = value * 34 + digit
    return value & 0x7FFFFFFFFFFFFFFF


def parse_uid_cache(data: bytes) -> dict[int, str]:
    if len(data) < 4:
        raise SystemExit("uid_cache.bin is truncated")
    count = struct.unpack_from("<I", data, 0)[0]
    pos = 4
    entries: dict[int, str] = {}
    for _ in range(count):
        if pos + 12 > len(data):
            raise SystemExit("uid_cache.bin entry header out of range")
        uid, length = struct.unpack_from("<Qi", data, pos)
        pos += 12
        if length <= 0 or pos + length > len(data):
            raise SystemExit("uid_cache.bin path out of range")
        entries[uid & 0x7FFFFFFFFFFFFFFF] = data[pos : pos + length].decode("utf-8")
        pos += length
    if pos != len(data):
        raise SystemExit(f"uid_cache.bin trailing bytes: parsed {pos} of {len(data)}")
    return entries


def mirror_tree(src: Path, dst: Path) -> int:
    linked = 0
    for root, dirs, files in os.walk(src):
        rel_root = Path(root).relative_to(src)
        (dst / rel_root).mkdir(parents=True, exist_ok=True)
        for name in files:
            s = Path(root) / name
            d = dst / rel_root / name
            if d.exists():
                d.unlink()
            try:
                os.link(s, d)
            except OSError:
                shutil.copy2(s, d)
            linked += 1
    return linked


def prepare_scan(godot_dir: Path, scan_dir: Path) -> None:
    if scan_dir.exists():
        shutil.rmtree(scan_dir)
    scan_dir.mkdir(parents=True)
    count = 0
    for root, dirs, files in os.walk(godot_dir):
        rel_root = Path(root).relative_to(godot_dir)
        target_root = scan_dir / rel_root
        target_root.mkdir(parents=True, exist_ok=True)
        file_set = set(files)
        for name in files:
            rel = rel_root / name
            if rel.as_posix() == ".godot/uid_cache.bin" or name.endswith(".tmp"):
                continue
            # Skip imported source files so the editor reuses existing .import + .godot/imported
            # metadata instead of re-importing and assigning new random UIDs.
            if (name + ".import") in file_set:
                continue
            s = Path(root) / name
            d = target_root / name
            try:
                os.link(s, d)
            except OSError:
                shutil.copy2(s, d)
            count += 1
    print(f"Prepared UID scan workspace: {scan_dir} ({count} linked/copied files)")


def write_entry(zout: zipfile.ZipFile, info: zipfile.ZipInfo, data: bytes, stored: bool) -> None:
    zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
    zi.compress_type = zipfile.ZIP_STORED if stored else info.compress_type
    zi.create_system = info.create_system
    zi.external_attr = info.external_attr
    zi.comment = info.comment
    zout.writestr(zi, data)


def serialize_uid_cache(entries: dict[int, str]) -> bytes:
    buf = bytearray(struct.pack("<I", len(entries)))
    for uid, path in entries.items():
        raw = path.encode("utf-8")
        buf += struct.pack("<Qi", uid, len(raw)) + raw
    return bytes(buf)


def room_scn_ext_uids(room_bytes: bytes) -> list[int]:
    pos = 24

    def u32() -> int:
        nonlocal pos
        val = struct.unpack_from("<I", room_bytes, pos)[0]
        pos += 4
        return val

    def u64() -> int:
        nonlocal pos
        val = struct.unpack_from("<Q", room_bytes, pos)[0]
        pos += 8
        return val

    def ustr() -> None:
        nonlocal pos
        n = u32()
        pos += n

    ustr()
    pos += 8 + 4 + 8
    pos += 4 * 11
    for _ in range(u32()):
        ustr()
    ext_uids = []
    for _ in range(u32()):
        ustr()
        ustr()
        ext_uids.append(u64() & 0x7FFFFFFFFFFFFFFF)
    return ext_uids


def patch_apk(apk: Path, official_apk: Path, godot_dir: Path, uid_cache: Path, out: Path | None) -> None:
    scanned_map = parse_uid_cache(uid_cache.read_bytes())

    with zipfile.ZipFile(official_apk) as z_official:
        official_map = parse_uid_cache(z_official.read(UID_CACHE_ENTRY))
        uid_map = dict(official_map)
        uid_map.update(scanned_map)
        uid_bytes = serialize_uid_cache(uid_map)
        print(f"UID cache merged: {len(official_map)} official + {len(scanned_map)} scanned = {len(uid_map)} UIDs ({len(uid_bytes)} bytes)")

        room_bytes = z_official.read("assets/" + ROOM_REL)
        if len(room_bytes) != 6999 or not room_bytes.startswith(b"RSRC"):
            raise SystemExit(f"Official room.scn has unexpected size/header: {len(room_bytes)}")

        target = out or apk.with_suffix(apk.suffix + ".patched.tmp")
        injected = 0
        verified_imports = 0
        with zipfile.ZipFile(apk) as zin, zipfile.ZipFile(target, "w", allowZip64=True) as zout:
            existing = set()
            for info in zin.infolist():
                existing.add(info.filename)
                if info.is_dir():
                    zout.writestr(info, b"")
                    continue
                if info.filename == "assets/" + ROOM_REL:
                    write_entry(zout, info, room_bytes, stored=True)
                elif info.filename == UID_CACHE_ENTRY:
                    write_entry(zout, info, uid_bytes, stored=True)
                else:
                    write_entry(zout, info, zin.read(info.filename), stored=info.filename in STORED_ENTRIES)

            for info in z_official.infolist():
                name = info.filename
                if info.is_dir() or not name.startswith("assets/") or name in existing:
                    continue
                is_import = name.endswith(".import")
                is_orphan_payload = name.startswith("assets/.godot/imported/")
                if not (is_import or is_orphan_payload or name == GIFTS_REL):
                    continue
                disk_path = godot_dir / name.removeprefix("assets/")
                data = z_official.read(name)
                if is_import:
                    if not disk_path.is_file():
                        continue
                    if hashlib.sha256(disk_path.read_bytes()).digest() != hashlib.sha256(data).digest():
                        raise SystemExit(f"SHA-256 mismatch between disk and official APK: {disk_path}")
                    verified_imports += 1
                zi = zipfile.ZipInfo(name, date_time=info.date_time)
                zi.compress_type = info.compress_type
                zi.create_system = info.create_system
                zi.external_attr = info.external_attr
                zout.writestr(zi, data)
                injected += 1

        with zipfile.ZipFile(target) as zcheck:
            names = set(zcheck.namelist())
            if "assets/" + ROOM_REL not in names or GIFTS_REL not in names:
                raise SystemExit("Patched APK is missing christmas_cabin room.scn or gifts.scn")
            packed_uids = parse_uid_cache(zcheck.read(UID_CACHE_ENTRY))
            missing_official = [p for u, p in official_map.items() if u not in packed_uids]
            if missing_official:
                raise SystemExit(f"Lost {len(missing_official)} official UIDs, e.g. {missing_official[:5]}")
            room_uids = [u for u in room_scn_ext_uids(room_bytes) if u != 0x7FFFFFFFFFFFFFFF]
            missing_room = [u for u in room_uids if u not in packed_uids]
            if missing_room:
                raise SystemExit(f"room.scn references {len(missing_room)} UIDs missing from uid_cache.bin: {missing_room}")
            unresolved = [
                (hex(u), p) for u, p in packed_uids.items()
                if p.startswith("res://") and ("assets/" + p[6:]) not in names and ("assets/" + p[6:] + ".remap") not in names
            ]
            if unresolved:
                print(f"INFO: {len(unresolved)} cached UIDs point to non-packed paths (same fallback behavior as Godot)")

    if out is None:
        os.replace(target, apk)
    print(
        f"Patched APK OK: {out or apk}\n"
        f"  room.scn: {len(room_bytes)} bytes (ZIP_STORED), {len(room_uids)}/{len(room_uids)} ext UIDs resolved\n"
        f"  uid_cache.bin: {len(packed_uids)} UIDs (ZIP_STORED), all {len(official_map)} official UIDs preserved\n"
        f"  injected entries: {injected} ({verified_imports} orphan .import SHA-256 verified)"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    p_scan = sub.add_parser("prepare-scan", help="Mirror .import and .godot caches for an editor UID scan")
    p_scan.add_argument("--godot-dir", type=Path, required=True)
    p_scan.add_argument("--scan-dir", type=Path, required=True)

    p_patch = sub.add_parser("patch", help="Patch an exported Quest APK in place (or to --out)")
    p_patch.add_argument("--apk", type=Path, required=True)
    p_patch.add_argument("--official-apk", type=Path, required=True)
    p_patch.add_argument("--godot-dir", type=Path, required=True)
    p_patch.add_argument("--uid-cache", type=Path, required=True)
    p_patch.add_argument("--out", type=Path)

    args = parser.parse_args()
    if args.command == "prepare-scan":
        prepare_scan(args.godot_dir.resolve(), args.scan_dir.resolve())
    else:
        patch_apk(
            args.apk.resolve(),
            args.official_apk.resolve(),
            args.godot_dir.resolve(),
            args.uid_cache.resolve(),
            args.out.resolve() if args.out else None,
        )


if __name__ == "__main__":
    main()
