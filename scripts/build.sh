#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
xcodebuild -project "$ROOT/DNSViewer.xcodeproj" -scheme DNSViewer \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$ROOT/build/DerivedData" build
mkdir -p "$ROOT/dist"
# Only replace this project's generated app.
rm -rf "$ROOT/dist/DNS Viewer.app"
ditto "$ROOT/build/DerivedData/Build/Products/Release/DNS Viewer.app" "$ROOT/dist/DNS Viewer.app"
codesign --verify --deep --strict "$ROOT/dist/DNS Viewer.app"
printf 'Built: %s/dist/DNS Viewer.app\n' "$ROOT"
