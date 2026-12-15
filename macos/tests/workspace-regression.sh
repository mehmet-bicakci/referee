#!/bin/zsh
set -eu
umask 077
here="${0:A:h}"
src="$here/../app"
test_home="$(mktemp -d /tmp/referee-webview-XXXXXXXX)"
trap 'rm -rf -- "$test_home"' EXIT
xcrun clang -Wno-deprecated-declarations -fobjc-arc -framework Cocoa -framework WebKit "$here/workspace-regression.m" -o "$test_home/check"
for suite in workspace sessions journal; do
    CFFIXED_USER_HOME="$test_home" HOME="$test_home" "$test_home/check" "$src" "$here/$suite-regression.js"
done
REFEREE_TEST_WEB_WIDTH=325 CFFIXED_USER_HOME="$test_home" HOME="$test_home" "$test_home/check" "$src" "$here/layout-regression.js"
