cask "bix" do
  version "1.1.3"
  sha256 "1fefd9d62824a1b820be20419d3a538f1029cfe9c8dd2ebe3441af14623f7263"

  url "https://github.com/Zzgb/Bix/releases/download/v#{version}/bix-macos-arm64.dmg"
  name "Bix"
  desc "轻量高性能的 macOS 原生代理客户端"
  homepage "https://github.com/Zzgb/Bix"

  depends_on arch: :arm64
  depends_on macos: ">= 14"

  app "Bix.app"
end
