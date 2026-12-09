#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
fixture=platform/mac-film-ray-profile/surface-precedence
out=${1:?new report directory}
mkdir "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-surface-order.XXXXXX")
remote=$(basename "$work")
case "$remote" in boo-surface-order.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1
    -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey
    -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=8
    -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
owned=0
cleanup() {
    if [[ "$owned" == 1 ]]; then
        ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote scratch cleanup pending: %s\n' "$remote" >&2
    fi
    ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true
    find "$work" -depth -delete
}
trap cleanup EXIT
python3 "$fixture/pack.py" "$work/cases.bin"
xcrun metal -std=metal3.0 -c "$fixture/query.metal" -o "$work/query.air"
xcrun metallib "$work/query.air" -o "$work/query.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc "$fixture/metal.mm" -framework Metal -framework Foundation -o "$work/metal"
"$work/metal" "$work/query.metallib" "$work/cases.bin" "$out/metal.bin" | tee "$out/metal.log"
[[ $(ssh "${opts[@]}" "$host" hostname | tr -d '\r') == iDream ]]
ssh "${opts[@]}" "$host" "mkdir $remote"
owned=1
scp -q "${opts[@]}" "$fixture/Cases.hpp" "$fixture/windows.cpp" "$fixture/windows.bat" "$fixture/query.hlsl" \
    platform/mac-film-shader-batch/mesh-d3d.cpp "$work/cases.bin" "$host:$remote/"
ssh "${opts[@]}" "$host" "cd $remote && windows.bat" | tee "$out/dxr.log"
scp -q "${opts[@]}" "$host:$remote/dxr.bin" "$out/dxr.bin"
python3 "$fixture/compare.py" "$work/cases.bin" "$out"
