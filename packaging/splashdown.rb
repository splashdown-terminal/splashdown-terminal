# Homebrew cask template. The release workflow (.github/workflows/release.yml) fills in the
# released version and the disk image's SHA-256, attaches the result to the GitHub release and
# puts it in the tap, splashdown-terminal/homebrew-tap. This copy keeps placeholders; do not publish it.
cask "splashdown" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/splashdown-terminal/splashdown-terminal/releases/download/v#{version}/Splashdown-#{version}.dmg"
  name "Splashdown"
  desc "Terminal for developers who run many sessions and AI agents"
  homepage "https://github.com/splashdown-terminal/splashdown-terminal"

  auto_updates true
  depends_on macos: :sonoma

  app "Splashdown.app"
  binary "#{appdir}/Splashdown.app/Contents/MacOS/splashdownctl"

  uninstall quit: "io.github.splashdown-terminal.splashdown"

  zap trash: [
    "~/Library/Application Support/Splashdown",
    "~/Library/Preferences/io.github.splashdown-terminal.splashdown.plist",
    "~/Library/Saved Application State/io.github.splashdown-terminal.splashdown.savedState",
  ]
end
