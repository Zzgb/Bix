cask "bix" do
  version "1.1.5"
  sha256 "d5c2b6d65f2d428bafb289aaccb5cb2f6deae3379b8bbe3c91dfb3c291ec1274"

  url "https://github.com/Zzgb/Bix/releases/download/v#{version}/bix-macos-arm64.dmg"
  name "Bix"
  desc "轻量高性能的 macOS 原生代理客户端"
  homepage "https://github.com/Zzgb/Bix"

  depends_on arch: :arm64

  app "Bix.app"
end
