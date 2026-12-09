#!/bin/bash
# Run from the M6 on the dedicated local Ethernet link. No interactive authentication.
set -euo pipefail
cd "$(dirname "$0")"; module="$PWD"; root="$(cd ../.. && pwd)"
helper="$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link"
"$helper" status
# Keep DXC artifacts outside the worktree and allocate a fresh scope on each host.
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-m2-batch.XXXXXX")
remote=$(basename "$work")
case "$remote" in boo-m2-batch.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2
    -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none
    -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no
    -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
# Windows mkdir fails on a collision. Only install cleanup after we own the directory.
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup() {
    ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote cleanup pending under Windows user home: %s\n' "$remote" >&2
    ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true
}
trap cleanup EXIT
printf 'Local shader batch evidence: %s\n' "$work"
scp -q "${opts[@]}" "$module/compile.ps1" "$module/stages.json" "$host:$remote/"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
dxc='D:/boo-sah-sah/mac-port-source/platform/mac-taipei/.build/platform-tools/dxc/bin/x64/dxc.exe'
ssh "${opts[@]}" "$host" "powershell -NoProfile -ExecutionPolicy Bypass -File $remote/compile.ps1 -Dxc $dxc -Shaders $remote/shaders -Output $remote/out"
scp -rq "${opts[@]}" "$host:$remote/out" "$work"
python3 "$module/verify.py" "$work/out" "$work/build" 2>&1 | tee "$work/results.txt"
# Draw the actual converted-shader fixture again on the PC in the same private directory.
# Keep the resident BTEX files on the PC, checking them against the Mac's copies first.
python3 - "$root/assets/textures" "$work/texture-hashes.json" <<'PY'
import pathlib,hashlib,sys,json
base=pathlib.Path(sys.argv[1]);pathlib.Path(sys.argv[2]).write_text(json.dumps({p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in base.glob('*.btex')}))
PY
scp -q "${opts[@]}" "$module/mesh-d3d.cpp" "$module/mesh-d3d.bat" "$module/check-textures.ps1" "$work/texture-hashes.json" "$work/build"/orchid-*.bin "$host:$remote/"
for caseid in cut29 cut36 facade0 facade1 facade2 glass pane canopy crystal police policeInside; do
    ssh "${opts[@]}" "$host" "cd $remote && mkdir $caseid"
    scp -q "${opts[@]}" "$work/build/$caseid"/orchid-*.bin "$host:$remote/$caseid/"
done
for caseid in glass pane canopy crystal police policeInside; do scp -q "${opts[@]}" "$work/build/$caseid/snapshot.rgba16f" "$work/build/$caseid/snapshot.r32f" "$host:$remote/$caseid/"; done
ssh "${opts[@]}" "$host" "cd $remote && powershell -NoProfile -ExecutionPolicy Bypass -File check-textures.ps1 && mesh-d3d.bat" 2>&1 | tee "$work/windows-mesh.txt"
for file in d3d.rgba16f d3d-distance.r32f d3d-dof.r32f; do scp -q "${opts[@]}" "$host:$remote/$file" "$work/build/$file"; done
python3 "$module/compare-mesh.py" "$work/build" | tee "$work/mesh-comparison.txt"
for mat in 29 36; do
    for file in d3d.rgba16f d3d-distance.r32f d3d-dof.r32f d3d-depth.d32f; do scp -q "${opts[@]}" "$host:$remote/cut$mat/$file" "$work/build/cut$mat/$file"; done
    python3 "$module/compare-mesh.py" "$work/build/cut$mat" --cutout | tee "$work/cut$mat-comparison.txt"
done
for kit in 0 1 2; do
    caseid="facade$kit"
    scp -q "${opts[@]}" "$host:$remote/$caseid/d3d*" "$work/build/$caseid/"
    python3 "$module/compare-mesh.py" "$work/build/$caseid" --facade | tee "$work/$caseid-comparison.txt"
done
for caseid in glass pane canopy crystal police policeInside; do
    for pattern in 'd3d*' 'fixed-d3d*' 'reject-d3d*'; do scp -q "${opts[@]}" "$host:$remote/$caseid/$pattern" "$work/build/$caseid/"; done
    case "$caseid" in canopy|crystal|police|policeInside) scp -q "${opts[@]}" "$host:$remote/$caseid/crop-d3d*" "$work/build/$caseid/" ;; esac
    case "$caseid" in police|policeInside) scp -q "${opts[@]}" "$host:$remote/$caseid/one-d3d*" "$work/build/$caseid/" ;; esac
    python3 "$module/compare-glass.py" "$work/build/$caseid" "$caseid" | tee "$work/$caseid-comparison.txt"
done
