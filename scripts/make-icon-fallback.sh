#!/bin/bash
# Refreshes Resources/AppIcon.icns, the flat icon used when the app is built without Xcode,
# from Resources/AppIcon.icon. Needs Xcode (Icon Composer's ictool), sips and iconutil.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
# ictool is inside Icon Composer: in the selected Xcode, the newest /Applications/Xcode*.app
# (xcode-select may point at the Command Line Tools), or a standalone /Applications/Icon Composer.app.
ictool=""
xcode="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1 || true)"
for composer in "$(xcode-select -p)/../Applications/Icon Composer.app" \
  ${xcode:+"$xcode/Contents/Applications/Icon Composer.app"} "/Applications/Icon Composer.app"; do
  if [ -x "$composer/Contents/Executables/ictool" ]; then ictool="$composer/Contents/Executables/ictool"; break; fi
done
[ -n "$ictool" ] || { echo "error: ictool not found; install Xcode 26 or later" >&2; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/AppIcon.iconset"
# macOS icons draw an 824 pt body on a 1024 pt canvas.
"$ictool" "$project_dir/Resources/AppIcon.icon" --export-image --output-file "$work/body.png" \
  --platform macOS --rendition Default --width 824 --height 824 --scale 1
sips -p 1024 1024 "$work/body.png" --out "$work/master.png" >/dev/null
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$work/master.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" "$work/master.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$work/AppIcon.iconset" -o "$project_dir/Resources/AppIcon.icns"
echo "Wrote Resources/AppIcon.icns"
