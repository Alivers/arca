# Releasing Arca

Releases are built on a Mac with Xcode 27 and published on GitHub as `v<version>` with two assets:

- `Arca-<version>.dmg`: the app with an Applications link, for people downloading by hand and for the Homebrew cask;
- `Arca-<version>.zip`: the same app, which Arca's in-app updater downloads (`AppRelease`, `Store.installArcaRelease`).

Both hold the same Developer ID signed, notarized and stapled `Arca.app`. Versions are semantic: `1.0.0-rc.1`, `1.0.0`, `1.0.1`. A release candidate is published as a GitHub pre-release; Arca offers pre-releases only to people running one, or who tick Include release candidates in Arca ▸ Check for Updates….

## One-time setup

1. An Apple Developer Program membership with a **Developer ID Application** certificate in the login keychain (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID Application; only the account holder can create one). Check with `security find-identity -v -p codesigning`.
2. A notarytool keychain profile, created once with an app-specific password from account.apple.com:

   ```sh
   xcrun notarytool store-credentials arca-notary --apple-id <apple id> --team-id <TEAMID>
   ```

3. For the Homebrew cask: a public tap repository `Alivers/homebrew-arca` with a `Casks/` folder.

## Cutting a release

1. Set the version in `VERSION`, update `README.md` where it names the version, and merge that to `main`.
2. On the Mac, from a clean checkout of that commit:

   ```sh
   ARCA_SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" ARCA_NOTARY_PROFILE=arca-notary bash scripts/release.sh
   ```

   It builds with the hardened runtime (`Resources/Arca.entitlements` allows the Apple Events Terminal hand-off needs), checks the signatures, notarizes and staples the app, zips it, builds, signs, notarizes and staples the disk image, and writes `dist/<version>/` with `Arca-<version>.zip`, `Arca-<version>.dmg`, `SHA256SUMS` and `arca.rb` (the cask). It publishes nothing.
3. Try the disk image on the Mac: open it, copy Arca to Applications, launch it, and check Arca ▸ About Arca shows the version.
4. Tag and publish (add `--prerelease` for a release candidate):

   ```sh
   git tag v<version> && git push origin v<version>
   gh release create v<version> dist/<version>/Arca-<version>.dmg dist/<version>/Arca-<version>.zip dist/<version>/SHA256SUMS \
     --title "Arca <version>" --notes-file <notes.md> [--prerelease]
   ```

   GitHub records each asset's SHA-256 (`digest`); the updater refuses a download that doesn't match it.
5. Copy `dist/<version>/arca.rb` to `Casks/arca.rb` in the tap and push it (stable releases; a release candidate can go to the tap too, for people who want it).

## An unsigned build

Without a Developer ID, `bash scripts/release.sh --unsigned` makes `dist/<version>-unsigned/` with `Arca-<version>.zip`, `Arca-<version>.dmg` and `SHA256SUMS` of an ad-hoc signed build: no name in any signature, no notarization and no cask. Its `ArcaDistribution` is `unsigned`, it records no source commit or folder, and its updater checks the releases but only links to the download, since there is no signature to check one against. Gatekeeper blocks it after a download: open it once, then allow it under System Settings → Privacy & Security → Open Anyway.

## What the in-app updater checks

A source build (`ArcaDistribution` is `source`) compares its commit with `main` instead (`AppUpdates.swift`). A downloaded build asks `GET /repos/Alivers/arca/releases` with the daily update check (and Arca ▸ Check for Updates…) and offers the newest later version that has an `Arca-<version>.zip` served from this repository's release downloads. Before replacing itself it checks the archive's SHA-256 against GitHub's digest (a release without one is not installed), lists the zip and refuses entries outside `Arca.app/`, `..` components and symbolic links before unpacking it, that the unpacked `Arca.app` is a real folder with the same bundle identifier and the offered version, that it is signed by a Developer ID certificate of the same team as the running app (Apple's Developer ID requirement: Developer ID CA, Developer ID Application leaf, team, identifier; strict validation of all nested code), and that Gatekeeper accepts it as `source=Notarized Developer ID` (`spctl --assess`; its exit status alone passes everything when Gatekeeper is turned off). Then it replaces the bundle, starts `arca-cli __relaunch <pid> <app>` from the new bundle and quits; the helper opens Arca again once the old process has exited. A copy installed from the cask (`/Applications/Arca.app` with a `Caskroom/arca` folder) runs `brew upgrade --cask alivers/arca/arca` instead, and a copy macOS runs translocated or from a folder Arca can't write links to the release page.
