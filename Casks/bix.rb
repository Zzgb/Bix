cask "bix" do
  version "1.1.4"
  sha256 "08aabec86bea0a17de5c86832ecb74a8d08472c15f2e2326b7d7034494cdbdc9"

  url "https://github.com/Zzgb/Bix/releases/download/v#{version}/bix-macos-arm64.dmg"
  name "Bix"
  desc "轻量高性能的 macOS 原生代理客户端"
  homepage "https://github.com/Zzgb/Bix"

  depends_on arch: :arm64

  app "Bix.app"
end
