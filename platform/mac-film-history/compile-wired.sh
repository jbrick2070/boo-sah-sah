#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"; module="$PWD"; root="$(cd ../.. && pwd)"
helper="$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link"
"$helper" status
work="${1:-$(mktemp -d "${TMPDIR:-/tmp}/boo-history-batch.XXXXXX")}"
remote=$(basename "$work")
case "$remote" in boo-history-batch.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup() { ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote cleanup pending: %s\n' "$remote" >&2; ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true; }
trap cleanup EXIT
scp -q "${opts[@]}" "$root/platform/mac-film-shader-batch/compile.ps1" "$module/stages.json" "$host:$remote/"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
dxc='D:/boo-sah-sah/mac-port-source/platform/mac-taipei/.build/platform-tools/dxc/bin/x64/dxc.exe'
ssh "${opts[@]}" "$host" "powershell -NoProfile -ExecutionPolicy Bypass -File $remote/compile.ps1 -Dxc $dxc -Shaders $remote/shaders -Output $remote/out"
scp -rq "${opts[@]}" "$host:$remote/out" "$work"
python3 "$module/translate.py" "$work/out" "$work/build"
printf 'History shader artifacts: %s\n' "$work"
