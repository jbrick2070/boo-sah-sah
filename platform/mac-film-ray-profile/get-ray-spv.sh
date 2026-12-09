#!/bin/bash
# Recreate one unmodified SPIR-V artifact with the pinned wired Windows DXC, no GPU use.
set -euo pipefail
cd "$(dirname "$0")/../..";out=$(cd "${1:?private scratch}" && pwd);ray=$(cd "${2:?verified ray build}" && pwd)
"$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link" status
remote=$(basename "$(mktemp -d "$out/boo-spv.XXXXXX")");case "$remote" in boo-spv.??????);;*)exit 2;;esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup(){ ssh "${opts[@]}" "$host" "rmdir /s /q $remote"; ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true; rmdir "$out/$remote"; }
trap cleanup EXIT
scp -rq "${opts[@]}" assets/shaders "$host:$remote/"
dxc='D:/boo-sah-sah/mac-port-source/platform/mac-taipei/.build/platform-tools/dxc/bin/x64/dxc.exe'
flags=''
for s in 0 1 2;do for pair in 'b 0' 't 64' 's 128' 'u 192';do read -r reg n <<<"$pair";flags+=" -fvk-$reg-shift $n $s";done;done
ssh "${opts[@]}" "$host" "cd $remote && $dxc -spirv -fspv-target-env=vulkan1.2 -fvk-use-dx-layout -fspv-reflect $flags -DM2_RT -O3 -Ges -WX -I shaders -T ps_6_5 -E PSMain shaders/m2_mesh.hlsl -Fo PSRay.spv"
scp -q "${opts[@]}" "$host:$remote/PSRay.spv" "$out/"
python3 - "$ray" "$out" <<'CHECK'
import sys,hashlib,json
from pathlib import Path
ray,out=map(Path,sys.argv[1:]);p=json.loads((ray/'provenance.json').read_text(encoding='utf-8-sig'))
assert hashlib.sha256((out/'PSRay.spv').read_bytes()).hexdigest()==p['outputs']['PSRay.spv']
CHECK
spirv-cross "$out/PSRay.spv" --msl --msl-version 30000 --output "$out/PSRay.metal"
