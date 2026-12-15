#!/bin/zsh
# Synthetic documents only. No archive, application storage or provider needed.
set -eu
umask 077
tests="${0:A:h}"
source_dir="${tests:h}/app"
work="$(mktemp -d "${TMPDIR:-/tmp}/referee-linked.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
xcrun clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -framework Cocoa -framework NaturalLanguage \
    -framework Vision -framework PDFKit -framework Quartz -framework CoreGraphics -I"$source_dir" \
    "$tests/linked-search.m" "$source_dir/kept.m" "$source_dir/evidence.m" -o "$work/check"
CFFIXED_USER_HOME="$work" HOME="$work" "$work/check" "$work/referee-linked-documents"
