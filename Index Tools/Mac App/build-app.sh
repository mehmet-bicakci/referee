#!/bin/zsh
set -eu
umask 077

source_dir="${0:A:h}"
if (( $# != 1 )) || [[ ! -d "$1" || ! -f "$1/Peer-Review-Index.html" || ! -d "$1/Index Tools" ]]; then
    print -u2 'usage: zsh build-app.sh <initialized archive directory>'
    exit 1
fi
archive="${1:A}"
if [[ "$archive" == "${source_dir:h:h}" ]]; then
    print -u2 'keep the archive separate from the source checkout.'
    exit 1
fi
legacy="$archive/peer review.app"
if [[ -e "$legacy" || -L "$legacy" ]]; then
    print -u2 'move the previous peer review.app outside the archive before installing referee.app.'
    exit 1
fi
destination="$archive/referee.app"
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
    <key>CFBundleIdentifier</key><string>local.peer-review-index.app</string>
    <key>CFBundleIconFile</key><string>peer-review.icns</string>
    <key>CFBundleExecutable</key><string>peer-review</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>CFBundleShortVersionString</key><string>1.2</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

xcrun clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -framework Cocoa \
    -framework Security -framework WebKit -framework PDFKit -framework Quartz -framework CoreText -framework CoreGraphics -framework UniformTypeIdentifiers \
    "$source_dir"/{peer-review,workspace,reader,drafts,evidence,assistant,report,plan,loopback,identity,inference,localmodel}.m -o "$bundle/Contents/MacOS/peer-review"
mkdir -p "$bundle/Contents/Resources"
cp "$source_dir"/{methods.js,review-plan.js,workspace.js,workspace.html,peer-review.icns} "$bundle/Contents/Resources/"
resources="$bundle/Contents/Resources"
mkdir "$resources/Source"
cp "$source_dir"/../Source/{build_index.py,manage_reviews.py,review_workflow.py,index.html,PDFHeaders.m,reviewer_helper.html} "$resources/Source/"
cp "$source_dir"/../Reviewer-Methodological-Guide.md "$resources/"
xcrun clang -fobjc-arc -O2 -mmacosx-version-min=14.0 -framework Foundation -framework PDFKit \
    "$resources/Source/PDFHeaders.m" -o "$resources/Source/peer-review-pdf"
codesign --force --sign - "$resources/Source/peer-review-pdf"
codesign --force --sign - "$bundle"
plutil -lint "$bundle/Contents/Info.plist"
codesign --verify --strict "$bundle"
"$bundle/Contents/MacOS/peer-review" --check-archive "$archive" >/dev/null || {
    print -u2 'archive verification failed. rebuild the index with the matching source before installation.'
    exit 1
}
mkdir -m 700 "$destination"
ditto --norsrc --noextattr "$bundle/Contents" "$destination/Contents"
# file provider can attach finder metadata to the copied app directory.
codesign --verify "$destination"
print -r -- "$destination"
