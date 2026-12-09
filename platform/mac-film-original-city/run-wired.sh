#!/bin/bash
# All PC traffic stays on the dedicated Mac en0 link, with key-only SSH.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"; evidence="${1:?Usage: run-wired.sh fixture-output-parent shader-batch-parent}"
shader_parent="${2:?Usage: run-wired.sh fixture-output-parent shader-batch-parent}"
python3 - "$shader_parent/out/provenance.json" <<'PY'
from pathlib import Path
import hashlib,json,sys
p=json.loads(Path(sys.argv[1]).read_text(encoding='utf-8-sig'))
paths=[Path('platform/mac-film-shader-batch/stages.json')]+[x for x in Path('assets/shaders').iterdir() if x.suffix in {'.h','.hlsl','.hlsli'}]
assert p['inputs']=={x.name:hashlib.sha256(x.read_bytes()).hexdigest() for x in paths},'Metal shader source provenance changed'
PY
helper="$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link"
"$helper" status
local_work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-wired.XXXXXX")
remote=$(basename "$local_work")
case "$remote" in boo-city-wired.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup() {
    ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote cleanup pending: %s\n' "$remote" >&2
    ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true
    rm -rf "$local_work"
}
trap cleanup EXIT
python3 platform/mac-film-original-city/make-windows.py "$local_work/mesh-d3d-city.cpp"
python3 - "$root/assets/textures" "$local_work/texture-hashes.json" <<'PY'
import pathlib,hashlib,json,sys
p=pathlib.Path(sys.argv[1]);names=['pbr_albedo_alpha.btex','pbr_normal.btex','pbr_ormt.btex','pbr_ibl_env.btex','city_rooms.btex','ms_ggx_lut.btex','local_probes.btex']
pathlib.Path(sys.argv[2]).write_text(json.dumps({n:hashlib.sha256((p/n).read_bytes()).hexdigest() for n in names}))
PY
scp -q "${opts[@]}" "$local_work/mesh-d3d-city.cpp" "$local_work/texture-hashes.json" platform/mac-film-shader-batch/check-textures.ps1 platform/mac-film-original-city/windows-city.bat "$host:$remote/"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
for name in taipei shenzhen; do
    ssh "${opts[@]}" "$host" "cd $remote && mkdir $name"
    scp -q "${opts[@]}" "$evidence/$name"/orchid-*.bin "$evidence/$name/city-kit.bin" "$host:$remote/$name/"
done
ssh "${opts[@]}" "$host" "cd $remote && powershell -NoProfile -ExecutionPolicy Bypass -File check-textures.ps1 && windows-city.bat"
for name in taipei shenzhen; do
    for file in d3d.rgba16f d3d-distance.r32f d3d-dof.r32f; do scp -q "${opts[@]}" "$host:$remote/$name/$file" "$evidence/$name/$file"; done
    python3 platform/mac-film-original-city/compare.py "$evidence/$name"
done
