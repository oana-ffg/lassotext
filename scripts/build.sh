#!/bin/bash
# Usage: build.sh [debug|release] [--universal]
set -euo pipefail
cd "$(dirname "$0")/.."
configuration="${1:-release}"
case "$configuration" in debug|release) ;; *) echo "Usage: $0 [debug|release] [--universal]" >&2; exit 2 ;; esac
options=(-c "$configuration")
case "${2:-}" in
  "") ;;
  --universal) options+=(--arch arm64 --arch x86_64) ;;
  *) echo "Usage: $0 [debug|release] [--universal]" >&2; exit 2 ;;
esac
swift build "${options[@]}"
bin_dir="$(swift build "${options[@]}" --show-bin-path)"
app="$PWD/dist/LassoText.app"
rm -rf "$app" # Generated, and leftovers would be signed and shipped.
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin_dir/LassoText" "$app/Contents/MacOS/LassoText"
cp Resources/Info.plist "$app/Contents/Info.plist"
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework \
  "$app/Contents/Frameworks/Sparkle.framework"
swift scripts/make-icon.swift Resources/LassoText.png "$app/Contents/Resources/AppIcon.icns"
# Sign locally by default. scripts/release.py signs and notarizes public builds.
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
