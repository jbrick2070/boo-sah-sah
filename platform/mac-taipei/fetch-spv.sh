#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Syncs this Mac checkout's HLSL sources and compile script into a scratch tree
# on the 5080, runs DXC there, and fetches the .spv files back. Never writes
# into D:\boo-sah-sah\mac-port-source.
# Windows SDK dxc.exe is built without SPIR-V CodeGen, so use the SPIR-V-enabled
# DXC binary installed on the 5080.

REMOTE_HOST="${FETCH_SPV_HOST:-jeffr@10.55.0.1}"
REMOTE_BUILD="${FETCH_SPV_BUILD:-D:\boo-sah-sah\spv-build}"
REMOTE_DXC="${FETCH_SPV_DXC:-D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe}"

build=".build"
mkdir -p "$build"

remote_build_slash="${REMOTE_BUILD//\\//}"

ssh "$REMOTE_HOST" "powershell -NoProfile -Command \"\$ErrorActionPreference = 'Stop'; Remove-Item -Recurse -Force -ErrorAction SilentlyContinue '${REMOTE_BUILD}\\assets\\shaders', '${REMOTE_BUILD}\\platform\\mac-taipei'; New-Item -ItemType Directory -Force -Path '${REMOTE_BUILD}\\assets', '${REMOTE_BUILD}\\platform\\mac-taipei' | Out-Null\""

scp -q -r ../../assets/shaders "${REMOTE_HOST}:${remote_build_slash}/assets/"
scp -q compile-shaders.ps1 preview.hlsl "${REMOTE_HOST}:${remote_build_slash}/platform/mac-taipei/"

remote_script="${REMOTE_BUILD}\\platform\\mac-taipei\\compile-shaders.ps1"
ssh "$REMOTE_HOST" "powershell -NoProfile -File \"${remote_script}\" -Dxc \"${REMOTE_DXC}\""

scp -q "${REMOTE_HOST}:${remote_build_slash}/platform/mac-taipei/.build/*.spv" "$build/"
