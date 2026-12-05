# Homebrew Cask template for SignForge Desktop (macOS Intel & Apple Silicon via Rosetta 2)
cask "signforge" do
  version "2.1.0"
  sha256 :no_check # Replace with SHA-256 of SignForge-v2.1.0-macOS-x64-Portable.tar.gz for homebrew-cask PR

  url "https://github.com/mostafaelzanaty865-max/SignForge/releases/download/v#{version}/SignForge-v#{version}-macOS-x64-Portable.tar.gz"
  name "SignForge"
  desc "Open-source iOS sideloading studio, Mach-O tweak injector, 1-tap JIT enabler & 7-day auto-renewal"
  homepage "https://github.com/mostafaelzanaty865-max/SignForge"

  binary "SignForge-macOS-x64/signforge"

  zap trash: [
    "~/Library/Application Support/SignForge",
  ]
end
