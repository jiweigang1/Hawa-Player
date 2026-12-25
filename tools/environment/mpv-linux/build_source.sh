#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)
work=${THRU3D_MPV_WORK:-"$HOME/.cache/thru3d-mpv"}
builder="$work/mpv-android/buildscripts"
mkdir -p "$work/tmp" "$repo/build/output/logs"
export TMPDIR="$work/tmp"
export PATH="$work/host-venv/bin:$PATH"
export cores=${QUEST_MPV_CORES:-8}
[[ "$cores" =~ ^[1-9][0-9]*$ ]] || { echo 'Invalid compile job count' >&2; exit 2; }

# The live flock, rather than a stale status file, prevents overlapping builds.
exec 9>"$work/build-source.lock"
flock -n 9 || { echo 'A source build already owns this environment' >&2; exit 3; }
python3 "$repo/tools/environment/mpv-linux/prepare_sources.py"
# The custom Blu-ray/DVD builds need the same ARM64 prefix before buildall.sh runs.
prefix="$builder/prefix/arm64"
mkdir -p "$prefix"
[[ -e "$prefix/usr" ]] || ln -s . "$prefix/usr"
[[ -e "$prefix/local" ]] || ln -s . "$prefix/local"
if [[ ! -f "$prefix/crossfile.txt" ]]; then
    cat >"$prefix/crossfile.txt" <<'CROSSFILE'
[built-in options]
buildtype = 'release'
default_library = 'static'
wrap_mode = 'nodownload'
prefix = '/usr/local'
[binaries]
c = 'aarch64-linux-android23-clang'
cpp = 'aarch64-linux-android23-clang++'
ar = 'llvm-ar'
nm = 'llvm-nm'
strip = 'llvm-strip'
pkgconfig = 'pkg-config'
pkg-config = 'pkg-config'
[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
CROSSFILE
fi
bash "$repo/tools/environment/mpv-linux/build_bluray.sh"
bash "$repo/tools/environment/mpv-linux/build_dvd.sh"

log="$repo/build/output/logs/mpv-source-build-$(date -u +%Y%m%dT%H%M%SZ).log"
options=(--arch arm64)
if [[ "${1:-}" == '--mpv-only' ]]; then
    options+=(-n)
elif [[ $# != 0 ]]; then
    echo 'Only --mpv-only is accepted (uses already built dependencies)' >&2
    exit 2
fi
python3 "$repo/tools/environment/mpv-linux/build_receipt.py" start "$log"
printf 'ARM64 source build; jobs=%s; log=%s\n' "$cores" "$log"
cd "$builder"
set +e
./buildall.sh "${options[@]}" mpv >"$log" 2>&1
status=$?
set -e
printf '\nQUEST_BUILD_EXIT_CODE=%s\n' "$status" >>"$log"
printf 'Source build exited %s; log=%s\n' "$status" "$log"
if [[ "$status" != 0 ]]; then
    python3 "$repo/tools/environment/mpv-linux/build_receipt.py" fail "$status"
    tail -n 60 "$log"
    exit "$status"
fi
python3 "$repo/tools/environment/mpv-linux/build_receipt.py" finish
printf 'Library outputs:\n'
find "$builder/prefix/arm64/lib" -maxdepth 1 -name '*.so*' -printf '%f -> %l\n'
