#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
work="${1:?private path work dir}"; remote=$(basename "$work")
case "$remote" in boo-history-test.??????) ;; *) exit 2;; esac
"$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link" status
build="${2:?translated history build}"
python3 check-build.py "$build" "$work/source-hashes.json"
python3 prepare-windows.py "$work/windows.cpp"
tar -cf "$work/inputs.tar" -C "$work" inputs windows.cpp source-hashes.json -C "$PWD" windows.bat -C "$PWD/../mac-film-post-batch" check-source.ps1 -C "$PWD/../../assets" shaders
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup(){ ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || echo "Remote cleanup pending: $remote" >&2; ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true; }
trap cleanup EXIT
scp -q "${opts[@]}" "$work/inputs.tar" "$host:$remote/"
ssh "${opts[@]}" "$host" "cd $remote && tar -xf inputs.tar && powershell -NoProfile -ExecutionPolicy Bypass -File check-source.ps1 && windows.bat" 2>&1 | tee "$work/windows-log.txt"
scp -q "${opts[@]}" "$host:$remote/results.tar" "$work/"
tar -xf "$work/results.tar" -C "$work"
