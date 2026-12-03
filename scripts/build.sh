#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
BUILD_OPTIONS=(-project "$ROOT/NetWhisker.xcodeproj" -scheme NetWhisker
  -configuration Release -destination 'platform=macOS' -derivedDataPath "$ROOT/build/DerivedData")
if [[ -n "${NETWHISKER_DEVELOPMENT_TEAM:-}" ]]; then
  BUILD_OPTIONS+=(CODE_SIGN_STYLE=Automatic "CODE_SIGN_IDENTITY=Apple Development" "DEVELOPMENT_TEAM=$NETWHISKER_DEVELOPMENT_TEAM")
fi
xcodebuild "${BUILD_OPTIONS[@]}" build
BUILT_APP="$ROOT/build/DerivedData/Build/Products/Release/NetWhisker.app"
WIDGET="$BUILT_APP/Contents/PlugIns/NetworkWidget.appex"
[[ "$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$WIDGET/Contents/Info.plist")" == com.apple.widgetkit-extension ]]
lipo "$WIDGET/Contents/MacOS/NetworkWidget" -verify_arch arm64 x86_64
codesign --verify --strict "$WIDGET"
mkdir -p "$ROOT/dist"
# Only replace this project's generated app.
rm -rf "$ROOT/dist/NetWhisker.app"
ditto "$BUILT_APP" "$ROOT/dist/NetWhisker.app"
codesign --verify --deep --strict "$ROOT/dist/NetWhisker.app"
printf 'Built: %s/dist/NetWhisker.app\n' "$ROOT"
