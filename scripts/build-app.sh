#!/bin/bash
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
build_dir="${ARCA_BUILD_DIR:-$project_dir/.build}"
configuration="${ARCA_CONFIGURATION:-release}"
# The version is the VERSION file (semantic: 1.0.0 or 1.0.0-rc.1). CFBundleShortVersionString gets only the
# numbers, which macOS wants; the full version goes to ArcaVersion, which the About panel, `arca --version` and the
# update check read. The build number is the commit count, so every later commit has a larger one.
version="${ARCA_VERSION:-$(tr -d '[:space:]' < "$project_dir/VERSION")}"
if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
  echo "error: version '$version' is not semantic (1.0.0 or 1.0.0-rc.1)" >&2; exit 1
fi
short_version="${version%%-*}"
build_number="${ARCA_BUILD_NUMBER:-$(git -C "$project_dir" rev-list --count HEAD 2>/dev/null || echo 1)}"
# ARCA_SIGN_IDENTITY ("Developer ID Application: Name (TEAMID)") signs with the hardened runtime and a secure
# timestamp, as notarization requires, and marks the build as a release (ArcaDistribution), which checks GitHub's
# releases for updates. Without it the build is ad-hoc signed: a source build that updates from its checkout, or,
# with ARCA_PACKAGE=1 (`scripts/release.sh --unsigned`), an unsigned download that checks releases but never
# replaces itself.
identity="${ARCA_SIGN_IDENTITY:-}"
distribution=source
sign() {
  if [ -n "$identity" ]; then
    codesign --force --options runtime --timestamp --sign "$identity" "$@"
  else
    codesign --force --sign - "$@"
  fi
}
# Only a Developer ID build is a release: the in-app updater checks downloads against the running app's
# Developer ID team, so any other identity (Apple Development, for testing the hardened runtime) stays a source build.
case "$identity" in
  "Developer ID Application:"*) distribution=release ;;
  *) if [ -n "${ARCA_PACKAGE:-}" ]; then distribution=unsigned; fi ;;
esac
# Which commit a source build is, for Arca > Check for Updates; read before building, so a commit made meanwhile isn't
# claimed. A packaged build updates from GitHub releases and leaves out its build folder, which means nothing on another Mac.
commit=""
modified=false
if [ "$distribution" = source ]; then
  commit="$(git -C "$project_dir" rev-parse HEAD 2>/dev/null || true)"
  if [ -n "$commit" ] && [ -n "$(git -C "$project_dir" status --porcelain --untracked-files=no 2>/dev/null)" ]; then modified=true; fi
fi
export CLANG_MODULE_CACHE_PATH="$build_dir/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$build_dir/module-cache"
for product in Arca arca-cli; do
  swift build --product "$product" --package-path "$project_dir" --scratch-path "$build_dir" --cache-path "$build_dir/cache" --config-path "$build_dir/config" --security-path "$build_dir/security" --disable-sandbox -c "$configuration"
done
bin_dir="$(swift build --package-path "$project_dir" --scratch-path "$build_dir" --disable-sandbox -c "$configuration" --show-bin-path)"
# ARCA_APP_PATH: where the bundle goes. An in-app update builds beside the running app and swaps it in when done.
app="${ARCA_APP_PATH:-$project_dir/Arca.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Arca" "$app/Contents/MacOS/Arca"
# The `arca` command and the optional Terminal `docker` (Settings → Terminal links both to it); nested code is
# signed before the app. An older build's arca-docker is removed, so its links show as needing a reinstall.
rm -f "$app/Contents/MacOS/arca-docker"
# So is the notarization ticket stapled to an earlier release built in the same place; it isn't this build's.
rm -f "$app/Contents/CodeResources"
cp "$bin_dir/arca-cli" "$app/Contents/MacOS/arca-cli"
# The linker's debug map names every source and object file by its full path in the build folder; a download leaves
# it out. Function names stay, so crash reports remain readable.
if [ "$distribution" != source ]; then strip -S "$app/Contents/MacOS/Arca" "$app/Contents/MacOS/arca-cli"; fi
sign --identifier dev.aliver.arca.cli "$app/Contents/MacOS/arca-cli"
# The icon is the Icon Composer package Resources/AppIcon.icon (written by scripts/make-icon.py).
# actool (Xcode) compiles it into Assets.car, which macOS draws with Liquid Glass in every
# appearance. The committed AppIcon.icns (scripts/make-icon-fallback.sh) is a flat render of the same
# icon: Finder's fallback, and the only icon when the app is built without Xcode.
rm -f "$app/Contents/Resources/Assets.car"
cp "$project_dir/Resources/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
icon_car=""
# actool ships with Xcode only. When xcode-select points at the Command Line Tools, use the newest
# /Applications/Xcode*.app instead, so a Mac that has Xcode still gets the Liquid Glass icon.
icon_developer_dir=""
if ! xcrun --find actool >/dev/null 2>&1; then
  xcode="$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1 || true)"
  if [ -n "$xcode" ] && DEVELOPER_DIR="$xcode/Contents/Developer" xcrun --find actool >/dev/null 2>&1; then
    icon_developer_dir="$xcode/Contents/Developer"
  fi
fi
actool() {
  if [ -n "$icon_developer_dir" ]; then DEVELOPER_DIR="$icon_developer_dir" xcrun actool "$@"; else xcrun actool "$@"; fi
}
if [ -n "$icon_developer_dir" ] || xcrun --find actool >/dev/null 2>&1; then
  icon_dir="$build_dir/icon"
  rm -rf "$icon_dir" && mkdir -p "$icon_dir"
  if actool "$project_dir/Resources/AppIcon.icon" --compile "$icon_dir" --output-format human-readable-text \
    --notices --warnings --errors --output-partial-info-plist "$icon_dir/partial.plist" --app-icon AppIcon \
    --include-all-app-icons --enable-on-demand-resources NO --development-region en --target-device mac \
    --minimum-deployment-target 27.0 --platform macosx >"$icon_dir/actool.log" 2>&1 && [ -f "$icon_dir/Assets.car" ]; then
    cp "$icon_dir/Assets.car" "$app/Contents/Resources/Assets.car"
    icon_car=yes
    echo "Icon: compiled Resources/AppIcon.icon into Assets.car"
  else
    cat "$icon_dir/actool.log" >&2
    echo "warning: actool could not compile Resources/AppIcon.icon; using Resources/AppIcon.icns" >&2
  fi
else
  echo "note: actool (Xcode) not found; the app gets the flat Resources/AppIcon.icns without Liquid Glass" >&2
fi
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Arca</string>
<key>CFBundleIdentifier</key><string>dev.aliver.arca</string>
<key>CFBundleName</key><string>Arca</string>
<key>CFBundleDisplayName</key><string>Arca</string>
<key>CFBundleVersion</key><string>@BUILD@</string>
<key>CFBundleShortVersionString</key><string>@SHORT@</string>
<key>ArcaVersion</key><string>@VERSION@</string>
<key>ArcaDistribution</key><string>@DISTRIBUTION@</string>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Aliver. MIT License.</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>27.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSAppleEventsUsageDescription</key><string>Arca opens an interactive container shell in Terminal when you choose Terminal.</string>
</dict></plist>
PLIST
plist="$app/Contents/Info.plist"
sed -i '' -e "s/@BUILD@/$build_number/" -e "s/@SHORT@/$short_version/" -e "s/@VERSION@/$version/" \
  -e "s/@DISTRIBUTION@/$distribution/" "$plist"
if [ -n "$commit" ]; then
  plutil -insert ArcaCommit -string "$commit" "$app/Contents/Info.plist"
  plutil -insert ArcaSourceFolder -string "$project_dir" "$app/Contents/Info.plist"
  plutil -insert ArcaSourceModified -bool "$modified" "$app/Contents/Info.plist"
fi
if [ -n "$icon_car" ]; then /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string AppIcon" "$app/Contents/Info.plist"; fi
# The app sends Apple Events to Terminal (shells, builds that need the user's shell), which the hardened runtime
# allows only with this entitlement.
if [ -n "$identity" ]; then
  sign --entitlements "$project_dir/Resources/Arca.entitlements" "$app"
else
  sign "$app"
fi
# A rebuilt bundle keeps its folder date, so Finder and the Dock may keep showing a cached old icon.
touch "$app"
echo "Built: $app ($version, build $build_number, $distribution)"
