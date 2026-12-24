# Homebrew cask, published in github.com/chillvanix/homebrew-tap as Casks/lantern.rb.
# The release workflow fills in version and sha256.
cask "lantern" do
  version "VERSION"
  sha256 "SHA256"

  url "https://github.com/chillvanix/Lantern/releases/download/v#{version}/Lantern-#{version}.dmg"
  name "Lantern"
  desc "Inspect running iOS apps: network, mocks, defaults, logs, files, databases"
  homepage "https://github.com/chillvanix/Lantern"

  depends_on macos: :sequoia

  app "Lantern.app"

  uninstall quit: "dev.lantern.mac"

  zap trash: [
    "~/Library/Application Support/Lantern",
    "~/Library/Logs/Lantern-update.log",
    "~/Library/Preferences/dev.lantern.mac.plist",
    "~/Library/Saved Application State/dev.lantern.mac.savedState",
  ]
end
