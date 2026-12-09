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
