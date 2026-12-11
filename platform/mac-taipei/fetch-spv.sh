#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Note: HLSL sources on the 5080 checkout (assets/shaders/* and
# platform/mac-taipei/preview.hlsl) must match this Mac checkout before running.
# Windows SDK dxc.exe is built without SPIR-V CodeGen, so use the SPIR-V-enabled
# DXC binary installed on the 5080.

REMOTE_HOST="${FETCH_SPV_HOST:-jeffr@10.55.0.1}"
REMOTE_REPO="${FETCH_SPV_REPO:-D:\boo-sah-sah\mac-port-source}"
REMOTE_DXC="${FETCH_SPV_DXC:-D:\boo-sah-sah\mac-port-source\platform\mac-taipei\.build\platform-tools\dxc\bin\x64\dxc.exe}"

build=".build"
mkdir -p "$build"

remote_script="${REMOTE_REPO}\\platform\\mac-taipei\\compile-shaders.ps1"
ssh "$REMOTE_HOST" "powershell -NoProfile -File \"${remote_script}\" -Dxc \"${REMOTE_DXC}\""

remote_spv_dir="${REMOTE_REPO//\\//}/platform/mac-taipei/.build"
scp -q "${REMOTE_HOST}:${remote_spv_dir}/*.spv" "$build/"
