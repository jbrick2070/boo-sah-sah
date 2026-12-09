#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"; module="$PWD"; root="$(cd ../.. && pwd)"; build="${1:?Usage: run-wired.sh <translated-build>}"
helper="$HOME/Library/Application Support/MouthLife QA/IDREAM Ethernet/idream-link"
"$helper" status
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-post-fixture.XXXXXX");remote=$(basename "$work")
case "$remote" in boo-post-fixture.??????) ;; *) exit 1;; esac
host=jeffr@10.55.0.1
opts=(-F /dev/null -4 -o BindInterface=en0 -o BindAddress=10.55.0.2 -o HostName=10.55.0.1 -o ProxyCommand=none -o ProxyJump=none -o BatchMode=yes -o PreferredAuthentications=publickey -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o ConnectTimeout=4 -o ControlMaster=auto -o ControlPersist=3m -o "ControlPath=/tmp/$remote.sock")
python3 "$module/check-build.py" "$build" "$work/source-hashes.json"
python3 "$module/make-fixtures.py" "$work"
xcrun swiftc -O "$module/fixture.swift" -o "$work/metal-fixture"
"$work/metal-fixture" "$build" "$work"
ssh "${opts[@]}" "$host" "mkdir $remote"
cleanup() { ssh "${opts[@]}" "$host" "rmdir /s /q $remote" || printf 'Remote cleanup pending: %s\n' "$remote" >&2; ssh "${opts[@]}" -O exit "$host" 2>/dev/null || true; }
trap cleanup EXIT
scp -q "${opts[@]}" "$module/d3d-run.bat" "$module/d3d-fixture.cpp" "$module/check-source.ps1" "$work/source-hashes.json" "$work"/*.constants "$work/hdr.rgba16f" "$work/depth.r32f" "$host:$remote/"
scp -rq "${opts[@]}" "$root/assets/shaders" "$host:$remote/"
ssh "${opts[@]}" "$host" "cd $remote && powershell -NoProfile -ExecutionPolicy Bypass -File check-source.ps1 && d3d-run.bat"
scp -q "${opts[@]}" "$host:$remote/d3d-*.rgba16f" "$work/"
python3 "$module/compare.py" "$work"
printf 'Post fixture evidence: %s\n' "$work"
