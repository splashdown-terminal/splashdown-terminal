# Homebrew cask template. The release workflow (.github/workflows/release.yml) fills in the
# released version and the disk image's SHA-256 and attaches the result to each GitHub release
# as `splashdown.rb`. This copy keeps placeholders; publish the release's splashdown.rb to a tap
# (for example splashdown-terminal/tap, then `brew install --cask splashdown-terminal/tap/splashdown`), not this file.
cask "splashdown" do
  version "0.0.0" # set by the release workflow
  sha256 :no_check # set by the release workflow to the disk image's SHA-256

  url "https://github.com/splashdown-terminal/splashdown-terminal/releases/download/v#{version}/Splashdown-#{version}.dmg"
  name "Splashdown"
  desc "Terminal for developers who run many sessions and AI agents"
  homepage "https://github.com/splashdown-terminal/splashdown-terminal"

  depends_on macos: ">= :sonoma"

  app "Splashdown.app"
  binary "#{appdir}/Splashdown.app/Contents/MacOS/splashdownctl"

  zap trash: [
    "~/Library/Application Support/Splashdown",
  ]
end
