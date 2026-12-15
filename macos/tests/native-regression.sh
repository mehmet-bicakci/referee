#!/bin/zsh
# Compile the production Objective-C classes. Isolate both review files and
# the application-support collection in a throwaway home. No model is linked.
set -eu
umask 077
here="${0:A:h}"
src="$here/../app"
test_home="$(mktemp -d /tmp/referee-native-XXXXXXXX)"
trap 'rm -rf -- "$test_home"' EXIT
mkdir -p "$test_home/Library/Application Support" "$test_home/fixture/index tools"
xcrun clang -fobjc-arc -O1 -Wall -mmacosx-version-min=14.0 -I"$src" \
    -framework Cocoa -framework NaturalLanguage -framework Security -framework Vision -framework PDFKit -framework Quartz \
    -framework CoreText -framework CoreGraphics \
    "$here/native-regression.m" "$src"/{drafts,kept,reader,evidence}.m -o "$test_home/runner"

# Use two separate processes to catch accidental reliance on cached state.
for phase in prepare reopen; do
    CFFIXED_USER_HOME="$test_home" HOME="$test_home" "$test_home/runner" "$phase"
done
