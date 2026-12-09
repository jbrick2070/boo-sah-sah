#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work="${1:?private path work dir}"; remote=$(basename "$work")
case "$remote" in boo-path-frame.??????) ;; *) exit 2;; esac
"$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link" status
python3 transfer.py "$work" "${2:?ray output}" "${3:?raster output}"
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup(){ ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || echo "Remote cleanup pending: $remote" >&2; ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true; }
trap cleanup EXIT
scp -q "${opts[@]}" "$work/inputs.tar" "$host:$remote/"
ssh "${opts[@]}" "$host" "cd $remote && tar -xf inputs.tar && powershell -NoProfile -ExecutionPolicy Bypass -File check-textures.ps1 && windows.bat"
scp -q "${opts[@]}" "$host:$remote/readbacks.tar" "$work/"
tar -xf "$work/readbacks.tar" -C "$work"
