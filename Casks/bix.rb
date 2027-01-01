cask "bix" do
  version "1.2.6"
  sha256 "2a120274bcfacd4c8b4f65e8d3b3ac58674f4100af3f73b5f0fdecfa4368602f"

  url "https://github.com/Zzgb/Bix/releases/download/v#{version}/bix-macos-arm64.dmg"
  name "Bix"
  desc "轻量高性能的 macOS 原生代理客户端"
  homepage "https://github.com/Zzgb/Bix"

  depends_on arch: :arm64

  app "Bix.app"
end
