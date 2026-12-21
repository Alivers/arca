# Homebrew cask template for Arca. scripts/release.sh fills in @VERSION@ and @SHA256@ (the disk image's checksum)
# and writes the result to dist/<version>/arca.rb, which goes to the tap (RELEASING.md).
cask "arca" do
  version "@VERSION@"
  sha256 "@SHA256@"

  url "https://github.com/Alivers/arca/releases/download/v#{version}/Arca-#{version}.dmg"
  name "Arca"
  desc "Native manager for Apple Container"
  homepage "https://github.com/Alivers/arca"

  depends_on arch: :arm64
  depends_on macos: ">= :golden_gate"
  depends_on formula: "container"

  app "Arca.app"

  zap trash: [
    "~/Library/Application Support/Arca",
    "~/Library/Caches/dev.local.arca",
    "~/Library/HTTPStorages/dev.local.arca",
    "~/Library/Preferences/dev.local.arca.plist",
    "~/Library/Saved Application State/dev.local.arca.savedState",
  ]
end
