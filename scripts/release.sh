#!/bin/bash
# Builds, signs, notarizes and packages one Arca release into dist/<version>/:
#   Arca-<version>.zip  the notarized, stapled app (what the in-app updater downloads)
#   Arca-<version>.dmg  the same app with an Applications link, signed, notarized and stapled
#   SHA256SUMS          checksums of both
#   arca.rb             the Homebrew cask for this version
# It publishes nothing: tagging and the GitHub release are separate steps (RELEASING.md).
#
# Needs Xcode, a "Developer ID Application" certificate in the keychain and a notarytool keychain profile:
#   ARCA_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" \
#   ARCA_NOTARY_PROFILE=arca-notary bash scripts/release.sh
# (create the profile once with `xcrun notarytool store-credentials arca-notary --apple-id … --team-id …`).
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
version="$(tr -d '[:space:]' < VERSION)"
identity="${ARCA_SIGN_IDENTITY:?set ARCA_SIGN_IDENTITY to a Developer ID Application identity (security find-identity -v -p codesigning)}"
profile="${ARCA_NOTARY_PROFILE:-arca-notary}"
out="$project_dir/dist/$version"
app="$project_dir/Arca.app"

case "$identity" in "Developer ID Application:"*) ;; *) echo "error: $identity is not a Developer ID Application identity" >&2; exit 1 ;; esac
if [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
  echo "error: shallow clone; the build number is the commit count, so build a release from a full clone" >&2; exit 1
fi
if [ -z "${ARCA_ALLOW_DIRTY:-}" ] && [ -n "$(git status --porcelain)" ]; then
  echo "error: the work tree has changes; a release is built from a commit (ARCA_ALLOW_DIRTY=1 to override)" >&2; exit 1
fi

# Submits a file for notarization and waits; prints Apple's log and fails unless it is accepted.
notarize() {
  local file="$1" result id status
  echo "Notarizing $(basename "$file")…"
  result="$(xcrun notarytool submit "$file" --keychain-profile "$profile" --wait --output-format json)"
  id="$(plutil -extract id raw -o - - <<<"$result")"
  status="$(plutil -extract status raw -o - - <<<"$result")"
  if [ "$status" != "Accepted" ]; then
    echo "error: notarization of $(basename "$file") ended as $status (submission $id)" >&2
    xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
    exit 1
  fi
  echo "Accepted (submission $id)"
}

rm -rf "$out" && mkdir -p "$out"
ARCA_SIGN_IDENTITY="$identity" ARCA_CONFIGURATION=release bash scripts/build-app.sh

echo "Checking the signature…"
codesign --verify --deep --strict --verbose=2 "$app"
# Read codesign's output first: `grep -q` exits on the first match, and under pipefail the SIGPIPE codesign then
# gets would fail the check.
for code in "$app" "$app/Contents/MacOS/arca-cli"; do
  details="$(codesign -dv "$code" 2>&1)"
  [[ "$details" == *"flags="*"(runtime)"* ]] || { echo "error: $code lacks the hardened runtime" >&2; exit 1; }
done
[ "$(/usr/libexec/PlistBuddy -c 'Print :ArcaVersion' "$app/Contents/Info.plist")" = "$version" ]
[ "$(/usr/libexec/PlistBuddy -c 'Print :ArcaDistribution' "$app/Contents/Info.plist")" = "release" ]

# The app first, so it carries its own ticket (stapled) inside both the zip and the disk image.
submission="$(mktemp -d)/Arca.zip"
ditto -c -k --keepParent "$app" "$submission"
notarize "$submission"
rm -f "$submission"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

zip="$out/Arca-$version.zip"
ditto -c -k --keepParent "$app" "$zip"

dmg="$out/Arca-$version.dmg"
staging="$(mktemp -d)"
ditto "$app" "$staging/Arca.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname "Arca $version" -srcfolder "$staging" -fs APFS -format UDZO -ov "$dmg"
rm -rf "$staging"
codesign --force --timestamp --sign "$identity" "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

(cd "$out" && shasum -a 256 "$(basename "$zip")" "$(basename "$dmg")" > SHA256SUMS)
dmg_sha="$(shasum -a 256 "$dmg" | cut -d' ' -f1)"
sed -e "s/@VERSION@/$version/" -e "s/@SHA256@/$dmg_sha/" packaging/homebrew/arca.rb > "$out/arca.rb"

echo
echo "Release $version is in $out:"
ls -l "$out"
