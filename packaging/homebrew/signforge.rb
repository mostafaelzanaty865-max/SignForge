# Homebrew Cask template for SignForge Desktop (macOS Intel & Apple Silicon via Rosetta 2)
cask "signforge" do
  version "2.1.0"
  sha256 "da48595c61a81c13504cb4375a6a937259521846d5ba041b2692c041b7e9aa7e"

  url "https://github.com/mostafaelzanaty865-max/SignForge/releases/download/v#{version}/SignForge-v#{version}-macOS-x64-Portable.tar.gz"
  name "SignForge"
  desc "Open-source iOS sideloading studio, Mach-O tweak injector, 1-tap JIT enabler & 7-day auto-renewal"
  homepage "https://mostafaelzanaty865-max.github.io/SignForge/"

  binary "SignForge-macOS-x64/signforge"

  zap trash: [
    "~/Library/Application Support/SignForge",
  ]
end
