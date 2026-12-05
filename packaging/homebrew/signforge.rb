# Homebrew Cask template for SignForge Desktop (macOS Apple Silicon)
cask "signforge" do
  version "2.1.0"
  sha256 :no_check # Replace with SHA-256 of SignForge-v2.1.0-macOS-arm64-Portable.tar.gz for homebrew-cask PR

  depends_on arch: :arm64

  url "https://github.com/mostafaelzanaty865-max/SignForge/releases/download/v#{version}/SignForge-v#{version}-macOS-arm64-Portable.tar.gz"
  name "SignForge"
  desc "Open-source iOS sideloading studio, Mach-O tweak injector, 1-tap JIT enabler & 7-day auto-renewal"
  homepage "https://github.com/mostafaelzanaty865-max/SignForge"

  binary "SignForge-macOS-arm64/signforge"

  zap trash: [
    "~/Library/Application Support/SignForge",
  ]
end
