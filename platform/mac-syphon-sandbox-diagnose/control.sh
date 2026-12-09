#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
stock="${BOO_SYPHON_CACHE_DIR:-$HOME/Library/Caches/org.boosahsah.mac-film/Syphon}/$commit"
instrumented="${1:?instrumented framework directory}"
[[ -d "$stock/Syphon.framework" && -f "$stock/revision" && $(<"$stock/revision") == "$commit" && -d "$instrumented/Syphon.framework" ]]
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-diag-control.XXXXXX")
server_pid=''
cleanup() {
 if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
 python3 - "$w" <<'PY'
import shutil,sys
shutil.rmtree(sys.argv[1])
PY
}
trap cleanup EXIT
printf 'plain control\n' > "$w/sentinel"
for mode in server client; do
 f="$stock";if [[ $mode == server ]]; then f="$instrumented";fi
 xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-syphon-sandbox/probe.mm -F"$f" -framework Syphon -framework Foundation -framework Metal -Wl,-rpath,"$f" -o "$w/$mode"
done
name="Boo Syphon instrument control $(basename "$w")"
"$w/server" server "$name" plain "$w/sentinel" >"$w/server.log" 2>&1 & server_pid=$!
set +e
"$w/client" client "$name" plain "$w/sentinel" >"$w/client.log" 2>&1
rc=$?
kill "$server_pid" 2>/dev/null;wait "$server_pid" 2>/dev/null;server_pid=''
set -e
cat "$w/server.log" "$w/client.log"
[[ $rc == 0 ]] && grep -q 'DIAG CFMessagePortCreateLocal .* result=created' "$w/server.log" && grep -q 'SERVER first GPU publication complete' "$w/server.log" && grep -q 'PASS: CLIENT matched all 9216 BGRA bytes' "$w/client.log" || { echo 'Instrumented plain sender control failed' >&2; exit 1; }
echo 'PASS instrumented unsandboxed sender to unmodified client'
