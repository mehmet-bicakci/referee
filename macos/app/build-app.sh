#!/bin/zsh
set -eu
umask 077

source_dir="${0:A:h}"
archive="${1:-${source_dir:h:h}}"
destination="$archive/referee.app"
if [[ -e "$archive/peer review.app" || -L "$archive/peer review.app" ]]; then
    print -u2 'move the previous app aside before installing referee.'
    exit 1
fi
if [[ -e "$destination" || -L "$destination" ]]; then
    print -u2 'referee.app already exists. move the old app aside before rebuilding.'
    exit 1
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/peer-review-app.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/referee.app"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>referee</string>
    <key>CFBundleDisplayName</key><string>referee</string>
    <key>CFBundleIdentifier</key><string>org.referee.review.mac3</string>
    <key>CFBundleIconFile</key><string>peer-review.icns</string>
    <key>CFBundleExecutable</key><string>peer-review</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>40</string>
    <key>CFBundleShortVersionString</key><string>3.0.1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

typeset -a arch_flags=()
if [[ "${REFEREE_UNIVERSAL:-0}" == 1 ]]; then
    arch_flags=(-arch arm64 -arch x86_64)
fi
xcrun clang "${arch_flags[@]}" -fobjc-arc -O2 -mmacosx-version-min=14.0 -framework Vision -framework Cocoa -framework NaturalLanguage \
    -framework Security -framework WebKit -framework PDFKit -framework Quartz -framework CoreText -framework CoreGraphics -framework UniformTypeIdentifiers \
    "$source_dir"/{peer-review,workspace,reader,kept,drafts,evidence,report-import,assistant,report,plan,loopback,identity,inference}.m -o "$bundle/Contents/MacOS/peer-review"
mkdir -p "$bundle/Contents/Resources"
cp "$source_dir"/{methods.js,review-tools.js,workspace.js,sessions.js,annotations.js,revisions.js,consistency.js,report-edits.js,journal-forms.js,workspace.html,peer-review.icns} "$bundle/Contents/Resources/"
mkdir -p "$bundle/Contents/Resources/helpers"
cp "$source_dir"/../helpers/{build_index.py,review_workflow.py,manage_reviews.py,referee_inbox.py} "$bundle/Contents/Resources/helpers/"
codesign --force --sign - "$bundle"
plutil -lint "$bundle/Contents/Info.plist"
codesign --verify --strict "$bundle"
mkdir -m 700 "$destination"
ditto --norsrc --noextattr "$bundle/Contents" "$destination/Contents"
# file provider can attach finder metadata to the copied app directory.
codesign --verify "$destination"
print -r -- "$destination"
