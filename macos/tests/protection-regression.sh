#!/bin/zsh
set -euo pipefail
umask 077
here="${0:A:h}"
src="$here/../app"
test_root="$(mktemp -d /tmp/referee-protection.XXXXXXXX)"
trap 'rm -rf -- "$test_root"' EXIT
xcrun clang -mmacosx-version-min=14.0 -fobjc-arc -Wall -O1 -framework Foundation -framework Security \
   -I "$src" "$src/drafts.m" "$here/protection-regression.m" -o "$test_root/protection"
CFFIXED_USER_HOME="$test_root" HOME="$test_root" "$test_root/protection"
