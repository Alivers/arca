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
#
# `bash scripts/release.sh --unsigned` needs neither: it makes the zip, the DMG and SHA256SUMS of an ad-hoc signed
# build in dist/<version>-unsigned/, with no name in any signature and no cask (Homebrew wants signed apps).
# Gatekeeper blocks such a download until it is allowed in System Settings → Privacy & Security, and the app checks
# GitHub's releases but never replaces itself (ArcaDistribution is `unsigned`).
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
version="$(tr -d '[:space:]' < VERSION)"
unsigned=""
case "${1:-}" in
  "") ;;
  --unsigned) unsigned=1 ;;
  *) echo "usage: scripts/release.sh [--unsigned]" >&2; exit 2 ;;
esac
if [ -n "$unsigned" ]; then
  identity=""
  out="$project_dir/dist/$version-unsigned"
else
  identity="${ARCA_SIGN_IDENTITY:?set ARCA_SIGN_IDENTITY to a Developer ID Application identity (security find-identity -v -p codesigning), or pass --unsigned}"
  out="$project_dir/dist/$version"
  case "$identity" in "Developer ID Application:"*) ;; *) echo "error: $identity is not a Developer ID Application identity" >&2; exit 1 ;; esac
fi
profile="${ARCA_NOTARY_PROFILE:-arca-notary}"
app="$project_dir/Arca.app"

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

# A download must not name the folder it was built in or the home folder: every byte of the bundle is searched.
check_no_local_paths() {
  local path
  for path in "$project_dir" "$HOME"; do
    if LC_ALL=C grep -rqF -- "$path" "$app"; then
      echo "error: $app contains the local path $path:" >&2
      LC_ALL=C grep -rlF -- "$path" "$app" >&2
      exit 1
    fi
  done
}

# Makes the disk image: the app and a link to Applications.
make_dmg() {
  local staging
  staging="$(mktemp -d)"
  ditto "$app" "$staging/Arca.app"
  ln -s /Applications "$staging/Applications"
  hdiutil create -volname "Arca $version" -srcfolder "$staging" -fs APFS -format UDZO -ov "$dmg"
  rm -rf "$staging"
}

rm -rf "$out" && mkdir -p "$out"
zip="$out/Arca-$version.zip"
dmg="$out/Arca-$version.dmg"

if [ -n "$unsigned" ]; then
  ARCA_SIGN_IDENTITY="" ARCA_PACKAGE=1 ARCA_CONFIGURATION=release bash scripts/build-app.sh
  echo "Checking the ad-hoc signature…"
  codesign --verify --deep --strict --verbose=2 "$app"
  details="$(codesign -dv "$app" 2>&1)"
  [[ "$details" == *"Signature=adhoc"* ]] || { echo "error: $app is not ad-hoc signed" >&2; exit 1; }
  [ "$(/usr/libexec/PlistBuddy -c 'Print :ArcaVersion' "$app/Contents/Info.plist")" = "$version" ]
  [ "$(/usr/libexec/PlistBuddy -c 'Print :ArcaDistribution' "$app/Contents/Info.plist")" = "unsigned" ]
  check_no_local_paths
  ditto -c -k --keepParent "$app" "$zip"
  make_dmg
  (cd "$out" && shasum -a 256 "$(basename "$zip")" "$(basename "$dmg")" > SHA256SUMS)
  echo
  echo "Unsigned build $version is in $out:"
  ls -l "$out"
  exit 0
fi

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
check_no_local_paths

# The app first, so it carries its own ticket (stapled) inside both the zip and the disk image.
submission="$(mktemp -d)/Arca.zip"
ditto -c -k --keepParent "$app" "$submission"
notarize "$submission"
rm -f "$submission"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

ditto -c -k --keepParent "$app" "$zip"

make_dmg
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
