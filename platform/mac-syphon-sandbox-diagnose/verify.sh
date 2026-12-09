#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-diag.XXXXXX")
cleanup() { python3 - "$w" <<'PY'
import shutil,sys
shutil.rmtree(sys.argv[1])
PY
}
trap cleanup EXIT
git init -q "$w/sdk"
git -C "$w/sdk" remote add origin https://github.com/Syphon/Syphon-Framework.git
GIT_TERMINAL_PROMPT=0 git -C "$w/sdk" fetch -q --depth=1 origin "$commit"
git -C "$w/sdk" checkout -q --detach FETCH_HEAD
[[ $(git -C "$w/sdk" rev-parse HEAD) == "$commit" ]]
python3 platform/mac-syphon-sandbox-diagnose/instrument.py "$w/sdk"
xcodebuild -quiet -project "$w/sdk/Syphon.xcodeproj" -scheme Syphon -configuration Release -derivedDataPath "$w/build" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build >"$w/build.log" 2>&1 || { cat "$w/build.log" >&2; exit 1; }
# The instrumented unsandboxed server must still exchange exact pixels with
# an unmodified stock-framework client before comparing sandboxed behavior.
bash platform/mac-syphon-sandbox-diagnose/control.sh "$w/build/Build/Products/Release"
python3 - "$w/matrix.sh" <<'PY'
from pathlib import Path
import sys
s=Path('platform/mac-syphon-sandbox/verify.sh').read_text()
a='cd "$(dirname "$0")/../.."';b='cd "$BOO_DIAG_REPO"'
assert s.count(a)==1;s=s.replace(a,b)
a=''' ditto "$cache/Syphon.framework" "$app/Contents/Frameworks/Syphon.framework"
 xcrun clang++''';b=''' # Plain processes use the existing, unmodified Syphon cache. Only sandboxed
 # processes use the diagnostic-only framework built from the pinned source.
 framework_path="$cache"; if [[ $mode == sandbox ]]; then framework_path="$BOO_DIAG_FRAMEWORKS"; fi
 ditto "$framework_path/Syphon.framework" "$app/Contents/Frameworks/Syphon.framework"
 xcrun clang++'''
assert s.count(a)==1;s=s.replace(a,b).replace('-F"$cache" -framework Syphon','-F"$framework_path" -framework Syphon')
Path(sys.argv[1]).write_text(s)
PY
BOO_DIAG_REPO="$root" BOO_DIAG_FRAMEWORKS="$w/build/Build/Products/Release" bash "$w/matrix.sh"
