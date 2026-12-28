#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="${1:?App bundle required}"
IDENTITY="${2:?Signing identity required}"
SOURCE="$ROOT/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
test -d "$SOURCE"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SOURCE" "$APP/Contents/Frameworks/Sparkle.framework"
python3 - "$APP/Contents/Frameworks/Sparkle.framework" "$IDENTITY" <<'PY'
from pathlib import Path
import subprocess, sys, time
framework = Path(sys.argv[1])
identity = sys.argv[2]
magics = {b'\xcf\xfa\xed\xfe', b'\xce\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xfe\xed\xfa\xce', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca', b'\xca\xfe\xba\xbf'}
def sign(path):
    cmd = ['codesign', '--force', '--options', 'runtime', '--timestamp',
           '--preserve-metadata=identifier,entitlements', '--sign', identity, str(path)]
    for attempt in range(12):
        res = subprocess.run(cmd)
        if res.returncode == 0:
            time.sleep(0.8)
            return
        if attempt < 11:
            time.sleep(min(6.0, 2.0 * (attempt + 1)))
    raise subprocess.CalledProcessError(res.returncode, cmd)
bundles = [p for p in framework.rglob('*') if p.is_dir() and not p.is_symlink() and p.suffix in ('.app', '.xpc')]
bundle_main_execs = {b / 'Contents' / 'MacOS' / b.stem for b in bundles}
for path in sorted(framework.rglob('*')):
    if path.is_file() and not path.is_symlink() and path not in bundle_main_execs:
        with path.open('rb') as stream:
            if stream.read(4) in magics:
                sign(path)
for path in sorted(bundles, key=lambda p: len(p.parts), reverse=True):
    sign(path)
sign(framework)
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(framework)], check=True)
PY
