#!/bin/zsh
set -eu
umask 077
tests="${0:A:h}"
source_dir="${tests:h}/app"
scratch="$(mktemp -d /tmp/referee-dashboard.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"

# Fail closed if the launch sequence changes. The test binary has no real archive locator.
python3 - "$source_dir/peer-review.m" <<'PY'
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text()
source = source[:source.index("int main(")]
locator = "NSBundle.mainBundle.bundleURL.URLByDeletingLastPathComponent"
if source.count(locator) != 1 or "NSHomeDirectory()" in source:
    raise SystemExit("review the changed archive lookup before testing")
source = source.replace(locator, "[NSURL fileURLWithPath:NSFileManager.defaultManager.currentDirectoryPath isDirectory:YES]")
for statement in ("[self.window makeKeyAndOrderFront:nil];", "[NSApp activateIgnoringOtherApps:YES];"):
    if source.count(statement) != 1:
        raise SystemExit("review the changed dashboard launch sequence before testing")
    source = source.replace(statement, "")
Path("dashboard-fixture.m").write_text(source)
PY

xcrun clang -fobjc-arc -mmacosx-version-min=14.0 -framework Cocoa \
    -I "$scratch" -I "$source_dir" "$tests/dashboard-regression.m" -o "$scratch/check"
CFFIXED_USER_HOME="$scratch" HOME="$scratch" "$scratch/check"
