#!/bin/bash
# Run from the M6 on the dedicated local Ethernet link. No interactive authentication.
set -euo pipefail
cd "$(dirname "$0")"; module="$PWD"; root="$(cd ../.. && pwd)"
query="${1:?retained ray shader output directory}";raster="${2:?retained raster build directory}"
helper="$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link"
"$helper" status
# Keep DXC artifacts outside the worktree and allocate a fresh scope on each host.
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-frame.XXXXXX")
remote=$(basename "$work")
case "$remote" in boo-ray-frame.??????) ;; *) exit 1;; esac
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
printf 'Local ray framebuffer evidence: %s\n' "$work"
python3 "$module/prepare-d3d.py" "$work/windows.cpp"
python3 - "$query" "$root" "$work" <<'CHECK'
import pathlib,json,hashlib,sys
query,root,work=map(pathlib.Path,sys.argv[1:]);p=json.loads((query/'provenance.json').read_text(encoding='utf-8-sig'))
def digest(f):return hashlib.sha256(f.read_bytes()).hexdigest()
for f in (root/'assets/shaders').iterdir():
    if f.suffix in ('.h','.hlsli','.hlsl') and digest(f)!=p['inputs'].get(f.name):raise ValueError('HLSL input drift: '+f.name)
for s in ('PSRay','PSRayCutout','PSRaySky'):
    if digest(query/(s+'.dxil'))!=p['outputs'].get(s+'.dxil'):raise ValueError('DXIL hash mismatch: '+s)
(work/'texture-hashes.json').write_text(json.dumps({f.name:digest(f) for f in (root/'assets/textures').glob('*.btex')}))
CHECK
bash "$module/run-metal.sh" "$work" "$query" "$raster"
ssh "${opts[@]}" "$host" "cd $remote && mkdir out"
scp -q "${opts[@]}" "$query/PSRay.dxil" "$query/PSRayCutout.dxil" "$query/PSRaySky.dxil" "$host:$remote/out/"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
scp -q "${opts[@]}" "$work/windows.cpp" "$module/acceleration-d3d.inc" "$module/windows.bat" "$root/platform/mac-film-shader-batch/check-textures.ps1" "$work/texture-hashes.json" "$host:$remote/"
for c in orchid cut29 cut36; do
    ssh "${opts[@]}" "$host" "cd $remote && mkdir $c";pkt="$raster/$c";if [[ $c == orchid ]]; then pkt="$raster";fi
    for n in scene vertices indices instances counts offsets; do scp -q "${opts[@]}" "$pkt/orchid-$n.bin" "$host:$remote/$c/"; done
done
ssh "${opts[@]}" "$host" "cd $remote && powershell -NoProfile -ExecutionPolicy Bypass -File check-textures.ps1 && windows.bat"
for c in orchid cut29 cut36;do
    for prefix in d3d masked-d3d;do scp -q "${opts[@]}" "$host:$remote/$c/$prefix-*.bin" "$work/$c/";done
done
python3 "$module/compare.py" "$work" "$raster"
if [[ "${BOO_KEEP_RAY_FRAME_RAW:-0}" != 1 ]]; then
    for c in orchid cut29 cut36; do rm -f "$work/$c"/*.bin; done
    rm -f "$work/frame-metal" "$work/windows.cpp"
fi
printf 'Compact framebuffer evidence: %s/evidence\n' "$work"
