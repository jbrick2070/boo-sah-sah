#!/bin/bash
# Explicitly scoped temporary Windows directory; all traffic pinned to direct Ethernet.
set -euo pipefail
cd "$(dirname "$0")";module="$PWD";root="$(cd ../.. && pwd)"
packet="${1:?M6 packet directory}";query="${2:?verified PSRay DXIL directory}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-d3d-replay.XXXXXX"); remote=$(basename "$work")
printf 'Local diagnostic workspace: %s\n' "$work"
case "$remote" in boo-d3d-replay.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=25 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
name=$(ssh "${opts[@]}" "$host" hostname | tr -d '\r')
[[ "$name" == iDream ]] || { printf 'Unexpected wired Windows host: %s\n' "$name" >&2;exit 1; }
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup() {
 ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote cleanup pending: %s\n' "$remote" >&2
 ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true
}
trap cleanup EXIT
python3 "$module/generate.py" "$work/windows.cpp"
python3 - "$query" "$root" "$work" "$packet" <<'PY'
import pathlib,json,hashlib,sys
query,root,work,packet=map(pathlib.Path,sys.argv[1:]);p=json.loads((query/'provenance.json').read_text(encoding='utf-8-sig'))
def digest(f):
 h=hashlib.sha256()
 with f.open('rb') as stream:
  for c in iter(lambda:stream.read(1024*1024),b''):h.update(c)
 return h.hexdigest()
for f in (root/'assets/shaders').iterdir():
 if f.suffix in ('.h','.hlsli','.hlsl') and digest(f)!=p['inputs'].get(f.name):raise ValueError('shader source drift: '+f.name)
if digest(query/'PSRay.dxil')!=p['outputs']['PSRay.dxil']:raise ValueError('PSRay DXIL hash mismatch')
names='scene.bin kit.bin vertices.bin indices.bin offsets.bin counts.bin instances.bin masks.bin draws.bin depth.r32 tensor.rgba16f'.split()
(work/'input-hashes.json').write_text(json.dumps({name:digest(packet/name) for name in names}|{'ps.cso':digest(query/'PSRay.dxil')}))
(work/'texture-hashes.json').write_text(json.dumps({f.name:digest(f) for f in (root/'assets/textures').glob('*.btex')}))
PY
ssh "${opts[@]}" "$host" "cd $remote && mkdir packet"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
scp -q "${opts[@]}" "$work/windows.cpp" "$module/replay.inc" "$module/windows.bat" "$query/PSRay.dxil" "$root/platform/mac-film-shader-batch/check-textures.ps1" "$work/texture-hashes.json" "$work/input-hashes.json" "$module/verify-inputs.ps1" "$host:$remote/"
tar -C "$packet" -cf - scene.bin kit.bin vertices.bin indices.bin offsets.bin counts.bin instances.bin masks.bin draws.bin depth.r32 tensor.rgba16f | ssh "${opts[@]}" "$host" "cd $remote\\packet && tar -xf -"
ssh "${opts[@]}" "$host" "cd $remote && powershell -NoProfile -ExecutionPolicy Bypass -File check-textures.ps1 && windows.bat && powershell -NoProfile -ExecutionPolicy Bypass -File verify-inputs.ps1"
printf 'PC compilation and input validation passed; beginning GPU replay.\n'
ssh "${opts[@]}" "$host" "cd $remote\\packet && ..\\windows.exe D:\\boo-sah-sah\\mac-port-source\\assets\\textures" | tee "$work/primary.log"
for n in 0 2 3 4 5 8; do scp -q "${opts[@]}" "$host:$remote/packet/d3d-$n.bin" "$work/"; done
python3 "$module/compare.py" "$packet" "$work" | tee "$work/primary.json"
python3 "$module/visualize.py" "$packet" "$work"
if [[ "${BOO_D3D_PREPASS:-0}" == 1 ]];then
 ssh "${opts[@]}" "$host" "cd $remote\\packet && ..\\windows.exe D:\\boo-sah-sah\\mac-port-source\\assets\\textures prepass" | tee "$work/prepass.log"
 for n in 0 2 3 4 5 8;do scp -q "${opts[@]}" "$host:$remote/packet/prepass-d3d-$n.bin" "$work/";done
 python3 "$module/compare.py" "$packet" "$work" --prepass | tee "$work/prepass.json"
 python3 "$module/visualize.py" "$packet" "$work" prepass
fi
python3 - "$work" <<'PY'
import pathlib,sys
for p in pathlib.Path(sys.argv[1]).glob('*.bin'):p.unlink()
PY
printf 'Compact evidence retained: %s\n' "$work"
