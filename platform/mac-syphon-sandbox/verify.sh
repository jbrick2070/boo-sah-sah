#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
cache="${BOO_SYPHON_CACHE_DIR:-$HOME/Library/Caches/org.boosahsah.mac-film/Syphon}/$commit"
[[ -d "$cache/Syphon.framework" && -f "$cache/revision" && $(<"$cache/revision") == "$commit" ]] || { echo 'Pinned Syphon framework cache unavailable; build the existing player cache first.' >&2; exit 2; }
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-sandbox.XXXXXX")
sentinel_dir=$(mktemp -d "$HOME/Library/Application Support/boo-syphon-sentinel.XXXXXX")
server_pid=''
runid=$(basename "$w" | tr -cd '[:alnum:]')
container="$HOME/Library/Containers/org.boosahsah.syphonsandbox.sandbox.$runid"
[[ ! -e "$container" ]] || { echo 'Refusing to reuse an existing test container' >&2; exit 1; }
cleanup() {
 if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
 python3 - "$w" "$sentinel_dir" <<'PY'
import pathlib,shutil,sys
for name in sys.argv[1:]:
 p=pathlib.Path(name)
 if p.exists():shutil.rmtree(p)
PY
 if [[ -d "$container" ]]; then printf 'Sandbox-managed test container retained: %s\n' "$container" >&2; fi
}
trap cleanup EXIT
printf 'sandbox access probe\n' > "$sentinel_dir/read-test"
for mode in plain sandbox; do
 app="$w/$mode.app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
 cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>org.boosahsah.syphonsandbox.${mode}.$runid</string><key>CFBundleExecutable</key><string>SyphonProbe</string><key>CFBundleName</key><string>Boo Syphon Sandbox Probe</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>LSBackgroundOnly</key><true/></dict></plist>
PLIST
 ditto "$cache/Syphon.framework" "$app/Contents/Frameworks/Syphon.framework"
 xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-syphon-sandbox/probe.mm -F"$cache" -framework Syphon -framework Foundation -framework Metal -Wl,-rpath,@executable_path/../Frameworks -o "$app/Contents/MacOS/SyphonProbe"
 codesign --force --sign - --timestamp=none "$app/Contents/Frameworks/Syphon.framework" >/dev/null 2>&1
 if [[ $mode == sandbox ]]; then codesign --force --sign - --timestamp=none --entitlements "$root/platform/mac-syphon-sandbox/entitlements.plist" "$app" >/dev/null 2>&1
 else codesign --force --sign - --timestamp=none "$app" >/dev/null 2>&1; fi
 codesign --verify --deep --strict "$app"
 if [[ $mode == sandbox ]]; then codesign -d --entitlements :- "$app" 2>/dev/null | python3 -c 'import plistlib,sys; assert plistlib.loads(sys.stdin.buffer.read()).get("com.apple.security.app-sandbox") is True'; fi
done
for pair in plain:plain sandbox:plain plain:sandbox sandbox:sandbox; do
 server=${pair%:*};client=${pair#*:};name="Boo sandbox probe $(basename "$w") $pair"
 "$w/$server.app/Contents/MacOS/SyphonProbe" server "$name" "$server" "$sentinel_dir/read-test" >"$w/server.log" 2>&1 & server_pid=$!
 set +e
 "$w/$client.app/Contents/MacOS/SyphonProbe" client "$name" "$client" "$sentinel_dir/read-test" >"$w/client.log" 2>&1
 client_rc=$?
 kill "$server_pid" 2>/dev/null
 wait "$server_pid" 2>/dev/null
 server_rc=$?
 server_pid=''
 set -e
 printf '\nCASE server=%s client=%s server_exit=%s client_exit=%s\n' "$server" "$client" "$server_rc" "$client_rc"
 cat "$w/server.log" "$w/client.log"
 grep -q "ACCESS expected=$server result=$([[ $server == sandbox ]] && printf denied || printf allowed)" "$w/server.log" || { echo 'Server sandbox enforcement unverified' >&2; exit 1; }
 if grep -q "SERVER initialized" "$w/server.log"; then
  grep -q "SERVER first GPU publication complete" "$w/server.log" || { echo 'Initialized server publication unverified' >&2; exit 1; }
 else
  printf 'SERVER did not initialize; no publication claimed.\n'
 fi
 grep -q "ACCESS expected=$client result=$([[ $client == sandbox ]] && printf denied || printf allowed)" "$w/client.log" || { echo 'Client sandbox enforcement unverified' >&2; exit 1; }
 if [[ $pair == plain:plain ]] && { [[ $client_rc != 0 ]] || ! grep -q "SERVER first GPU publication complete" "$w/server.log"; }; then echo 'Unsandboxed positive control failed' >&2; exit 1; fi
done
printf '\nCompleted sandbox interoperability matrix; inspect each client result above.\n'
