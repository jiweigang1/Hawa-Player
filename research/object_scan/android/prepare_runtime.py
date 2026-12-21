#!/usr/bin/env python3
"""Prepare and verify the photo scanner runtime.

Local development builds without the private object_scan sources restore the
pinned OpenCV and trainer binaries from a previously packaged device APK.
"""
from __future__ import annotations

import argparse
import hashlib
import zipfile
from pathlib import Path

WORKSPACE = Path(__file__).resolve().parents[3]
PRODUCTION = WORKSPACE / "build" / "object-scan" / "production"
DEVICE_APK = WORKSPACE / "build" / "device-apk" / "Thru3D-QUEST-0.20.5-official.apk"

RUNTIME_FILES = {
    "assets/photo-scan/fit.cl": (
        9144,
        "5b88d7d882f04a49e6e7ef1f945fb3c9e0462d86ca2d9989d2ce0a152bd1c4e2",
    ),
    "assets/photo-scan/u2netp.onnx": (
        4574861,
        "309c8469258dda742793dce0ebea8e6dd393174f89934733ecc8b14c76f4ddd8",
    ),
    "jni/arm64-v8a/libopencv_java4.so": (
        23465088,
        "144bbc9ad0b0bac4ba58f7d53198aead64379e5314f68200968c703d2c1c14ab",
    ),
    "jni/arm64-v8a/libquest_photo_scan.so": (
        264568,
        "075abe08f33c3103b2907883f08f720088bf47d9a290f9e87fe8e5f82700c467",
    ),
}


def apk_entry(relative: str) -> str:
    if relative.startswith("jni/"):
        return f"lib/{relative.removeprefix('jni/')}"
    return relative


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def check_bytes(label: str, data: bytes, size: int, sha256: str) -> None:
    if len(data) != size or digest(data) != sha256:
        raise SystemExit(f"Photo scanner runtime mismatch: {label}")


def prepare() -> None:
    missing = []
    for relative, (size, sha256) in RUNTIME_FILES.items():
        target = PRODUCTION / relative
        if target.is_file():
            check_bytes(str(target), target.read_bytes(), size, sha256)
        else:
            missing.append((relative, target, size, sha256))
    if not missing:
        return
    if not DEVICE_APK.is_file():
        raise SystemExit(
            "Missing photo scanner runtime and device APK: "
            + ", ".join(relative for relative, _, _, _ in missing)
        )
    with zipfile.ZipFile(DEVICE_APK) as archive:
        for relative, target, size, sha256 in missing:
            entry = apk_entry(relative)
            data = archive.read(entry)
            check_bytes(entry, data, size, sha256)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)


def verify_apk(apk_path: Path) -> None:
    with zipfile.ZipFile(apk_path) as archive:
        names = set(archive.namelist())
        for relative, (size, sha256) in RUNTIME_FILES.items():
            entry = apk_entry(relative)
            if entry not in names:
                raise SystemExit(f"APK is missing photo scanner entry: {entry}")
            check_bytes(f"{apk_path}!{entry}", archive.read(entry), size, sha256)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--download", action="store_true", help="Accepted for Gradle compatibility.")
    parser.add_argument("--verify-apk", type=Path, help="Verify packaged photo scanner entries in an APK.")
    args = parser.parse_args()
    if args.verify_apk:
        verify_apk(args.verify_apk)
    else:
        prepare()


if __name__ == "__main__":
    main()
