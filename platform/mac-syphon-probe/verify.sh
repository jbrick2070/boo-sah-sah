#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
repo_root="$PWD"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-probe.XXXXXX")
server_pid=''
cleanup() {
    if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
# Pin the official SDK source; never install to a system or user framework directory.
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
git init -q "$tmp/sdk"
git -C "$tmp/sdk" remote add origin https://github.com/Syphon/Syphon-Framework.git
GIT_TERMINAL_PROMPT=0 git -C "$tmp/sdk" fetch -q --depth=1 origin "$commit"
git -C "$tmp/sdk" checkout -q --detach FETCH_HEAD
[[ $(git -C "$tmp/sdk" rev-parse HEAD) == "$commit" ]]
xcodebuild -quiet -project "$tmp/sdk/Syphon.xcodeproj" -scheme Syphon -configuration Release \
    -derivedDataPath "$tmp/build" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build >"$tmp/build.log" 2>&1 || {
    cat "$tmp/build.log" >&2; exit 1;
}
frameworks="$tmp/build/Build/Products/Release"
xcrun clang++ -std=c++20 -O2 -fobjc-arc "$repo_root/platform/mac-syphon-probe/probe.mm" \
    -F"$frameworks" -framework Syphon -framework Foundation -framework Metal \
    -Wl,-rpath,"$frameworks" -o "$tmp/probe"
server_name="Boo Sah Sah probe $(basename "$tmp")"
"$tmp/probe" server "$server_name" >"$tmp/server.log" 2>&1 &
server_pid=$!
set +e
"$tmp/probe" client "$server_name"
client_rc=$?
wait "$server_pid"
server_rc=$?
server_pid=''
set -e
cat "$tmp/server.log"
if (( client_rc != 0 || server_rc != 0 )); then
    printf 'Syphon probe failed: client=%s server=%s\n' "$client_rc" "$server_rc" >&2
    exit 1
fi
