#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--skip-build" ) ]]; then
  printf 'Usage: %s [--skip-build]\n' "$0" >&2
  exit 2
fi
if [[ $# -eq 0 ]]; then
  "$ROOT/scripts/build.sh"
fi

APP="$ROOT/dist/NetWhisker.app"
DMG_NAME="NetWhisker.dmg"
[[ -d "$APP" ]] || { printf 'Build the app first: %s\n' "$APP" >&2; exit 1; }
codesign --verify --deep --strict "$APP"

mkdir -p "$ROOT/build" "$ROOT/dist"
STAGING_ROOT="$(mktemp -d "$ROOT/build/dmg.XXXXXX")"
MOUNT_POINT="$STAGING_ROOT/mount"
MOUNTED=false
cleanup() {
  if [[ "$MOUNTED" == true ]]; then
    if ! hdiutil detach "$MOUNT_POINT" >/dev/null; then
      printf 'Could not detach the verification volume; retained %s\n' "$STAGING_ROOT" >&2
      return
    fi
  fi
  rm -rf "$STAGING_ROOT"
}
trap cleanup EXIT

mkdir -p "$STAGING_ROOT/contents" "$MOUNT_POINT"
ditto "$APP" "$STAGING_ROOT/contents/NetWhisker.app"
ln -s /Applications "$STAGING_ROOT/contents/Applications"
hdiutil create -volname 'NetWhisker' -fs HFS+ -format UDZO \
  -srcfolder "$STAGING_ROOT/contents" "$STAGING_ROOT/$DMG_NAME"
hdiutil verify "$STAGING_ROOT/$DMG_NAME"

# Mount only our new image, without opening Finder or running the app.
MOUNTED=true
hdiutil attach -readonly -nobrowse -noautoopen \
  -mountpoint "$MOUNT_POINT" "$STAGING_ROOT/$DMG_NAME" > "$STAGING_ROOT/attach.log"
[[ "$(readlink "$MOUNT_POINT/Applications")" == /Applications ]]
codesign --verify --deep --strict "$MOUNT_POINT/NetWhisker.app"
cmp "$APP/Contents/MacOS/NetWhisker" "$MOUNT_POINT/NetWhisker.app/Contents/MacOS/NetWhisker"
WIDGET_EXECUTABLE="Contents/PlugIns/NetworkWidget.appex/Contents/MacOS/NetworkWidget"
cmp "$APP/$WIDGET_EXECUTABLE" "$MOUNT_POINT/NetWhisker.app/$WIDGET_EXECUTABLE"
hdiutil detach "$MOUNT_POINT"
MOUNTED=false

(
  cd "$STAGING_ROOT"
  shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"
)
mv -f "$STAGING_ROOT/$DMG_NAME" "$ROOT/dist/$DMG_NAME"
mv -f "$STAGING_ROOT/$DMG_NAME.sha256" "$ROOT/dist/$DMG_NAME.sha256"
printf 'Packaged: %s/dist/%s\n' "$ROOT" "$DMG_NAME"
