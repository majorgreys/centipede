# Homebrew cask for Centipede. This repo doubles as the tap:
#
#   brew tap majorgreys/centipede https://github.com/majorgreys/centipede
#   brew install --cask centipede
#
# `version` and `sha256` are rewritten by scripts/update-cask.sh, which
# scripts/publish.sh runs after a release. Don't edit them by hand.
cask "centipede" do
  version "0.2.0"
  sha256 "4bc557cc886b1a7c08315ae5ce377f6e60d35cd1c89d0e0082819b903986bc88"

  url "https://github.com/majorgreys/centipede/releases/download/v#{version}/Centipede-#{version}.zip"
  name "Centipede"
  desc "Menu bar controller, CLI and MCP server for Roon"
  homepage "https://github.com/majorgreys/centipede"

  livecheck do
    url :url
    strategy :github_latest
  end

  # The app updates itself with Sparkle.
  auto_updates true
  depends_on macos: :sonoma

  app "Centipede.app"
  # The CLI and the MCP server ship inside the app.
  binary "#{appdir}/Centipede.app/Contents/Helpers/centipede"
  binary "#{appdir}/Centipede.app/Contents/Helpers/centipede-mcp"

  # Centipede is self-signed, not notarized, so Gatekeeper would block the
  # first launch until the user clicks Open Anyway in System Settings.
  # The download is already checked against sha256 above.
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/Centipede.app"]
  end

  uninstall quit: "io.github.majorgreys.Centipede"

  # Not ~/.config/centipede as a whole: a maintainer's signing identity and
  # Sparkle key live there too (codesign/, sparkle/).
  zap trash: [
    "~/.config/centipede/config.json",
    "~/.config/centipede/history.jsonl",
    "~/.config/centipede/hqplayer.json",
    "~/.config/centipede/hub.json",
    "~/.config/centipede/install.json",
    "~/.config/centipede/library.db*",
    "~/.config/centipede/moods",
    "~/.config/centipede/token",
    "~/Library/Caches/io.github.majorgreys.Centipede",
    "~/Library/HTTPStorages/io.github.majorgreys.Centipede",
    "~/Library/Preferences/io.github.majorgreys.Centipede.plist",
  ]

  caveats <<~EOS
    Centipede is self-signed and not notarized. This cask removes the
    quarantine flag so the app opens without the Gatekeeper prompt.

    On first launch, allow Local Network access and approve the
    "centipede" extension in Roon (Settings > Extensions).
  EOS
end
