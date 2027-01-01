#!/usr/bin/env bash
set -euo pipefail

# 构建并签名 macOS 原生客户端；只支持需要独立标识与代码签名校验的正式/自用流程。
# CI 由 .github/workflows/build-macos.yml 注入签名 env；本地开发请运行 scripts/build-macos-local.sh。
usage() {
  cat <<'EOF'
用法：bash scripts/build-macos-native.sh [--arch arm64|amd64] [--release]
选项：
  --release   发布构建：打包后把 Casks/bix.rb 的 version 与 sha256 同步为本次构建结果；
              不加则为测试构建，不改动 cask
环境变量：
  NODEX_NATIVE_SIGN_IDENTITY                 代码签名证书 SHA-1 指纹（40 位十六进制）
  NODEX_NATIVE_SIGN_KEYCHAIN                 已导入该证书与私钥的钥匙串路径
  NODEX_NATIVE_SIGN_KEYCHAIN_PASSWORD_FILE   读取钥匙串密码的文件（仅本机可读）
输出：.cache/macos-packages/bix-macos-<arch>.dmg
EOF
}
fail() { printf '%s\n' "$*" >&2; exit 1; }
arch=arm64
release=0
while (($#)); do
  case "$1" in
    --arch) [[ $# -ge 2 ]] || fail '请提供架构：arm64 或 amd64'; case "$2" in arm64|amd64) arch="$2" ;; *) fail '支持的架构为 arm64 或 amd64' ;; esac; shift 2 ;;
    --release) release=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ "$(uname -s)" == Darwin ]] || fail '需要在 macOS 上构建'
root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$root"
for tool in node swiftc clang xcrun go lipo ditto codesign security sips iconutil; do command -v "$tool" >/dev/null || fail "缺少构建工具 $tool"; done

sign_identity="${NODEX_NATIVE_SIGN_IDENTITY:-}"
sign_keychain="${NODEX_NATIVE_SIGN_KEYCHAIN:-}"
sign_pass_file="${NODEX_NATIVE_SIGN_KEYCHAIN_PASSWORD_FILE:-}"
[[ "$sign_identity" =~ ^[0-9A-Fa-f]{40}$ ]] || fail '缺少签名证书 SHA-1：请本地运行 scripts/build-macos-local.sh，CI 需配置签名 secrets'
[[ -n "$sign_keychain" && -f "$sign_keychain" ]] || fail "未找到签名钥匙串：$sign_keychain"
[[ -n "$sign_pass_file" && -f "$sign_pass_file" ]] || fail "未找到钥匙串密码文件：$sign_pass_file"
bundle_id="${NODEX_NATIVE_BUNDLE_ID:-io.github.zzgb.bix}"
[[ "$bundle_id" == "io.github.zzgb.bix" ]] || fail '此产品的 Bundle ID 固定为 io.github.zzgb.bix，以匹配 helper 的签名校验'

case "$arch" in
  arm64) swift_target=arm64; goarch=arm64; xcode_arch=arm64 ;;
  amd64) swift_target=x86_64; goarch=amd64; xcode_arch=x86_64 ;;
esac
cache="$root/.cache/macos-native/$arch"
build_dir="$cache/build"
app_dir="$cache/Bix.app"
rm -rf -- "$build_dir" "$app_dir"
mkdir -p "$build_dir" "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$cache/module-cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
min_version=14.0
export NODE_BINARY="${NODE_BINARY:-$(command -v node)}"
export GOWORK=off GOOS=darwin GOARCH="$goarch" CGO_ENABLED=1
export CC CGO_CFLAGS CGO_LDFLAGS
CC="$(xcrun --sdk macosx -f clang)"
CGO_CFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
CGO_LDFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
export GOPATH="$root/.cache/go"
export GOMODCACHE="$root/.cache/go/pkg/mod"
export GOCACHE="$root/.cache/go-build"
export GOTMPDIR="$root/.cache/go-tmp"
export TMPDIR="$root/.cache/tmp"
export GOENV=off
mkdir -p "$GOPATH" "$GOMODCACHE" "$GOCACHE" "$GOTMPDIR" "$TMPDIR" "$build_dir/module-cache"

echo '==> 准备内核并构建 Go c-archive'
(
  cd "$root/native/core-adapter"
  "$NODE_BINARY" scripts/prepare-mihomo.mjs
  "$NODE_BINARY" scripts/prepare-geo.mjs
  go build -trimpath -buildmode=c-archive -tags 'with_gvisor nodex_geo_bundle' -ldflags='-s -w' -o "$build_dir/libNodexCore.a" ./macosbind
)

shared="$root/apps/macos-native/Bridge"
echo '==> 编译原生桥接'
clang -c -fobjc-arc -fmodules -fmodules-cache-path="$build_dir/module-cache" -mmacosx-version-min="$min_version" -arch "$xcode_arch" \
  -I "$shared" -I "$build_dir" "$shared/NodexGoCoreBridge.m" -o "$build_dir/NodexGoCore.o"

echo '==> 编译 Nodex 原生客户端'
swift_files=(
  "$shared/NodexShared.swift"
  "$shared/NodexRuntime.swift"
  "$shared/NodexVPN.swift"
  "$shared/NodexDesktopController.swift"
)
for file in "$root"/apps/macos-native/Sources/*.swift; do swift_files+=("$file"); done
swiftc -O -parse-as-library -swift-version 5 \
  -target "$swift_target-apple-macos$min_version" -sdk "$sdk" \
  -module-cache-path "$cache/module-cache" \
  -DNODEX_STANDALONE_TUN \
  -I "$shared" -import-objc-header "$root/apps/macos-native/Sources/NodexNative-Bridging-Header.h" \
  "$build_dir/libNodexCore.a" -framework CoreFoundation \
  -framework Foundation -framework AppKit -framework SwiftUI -framework Combine \
  -framework Security -framework CryptoKit -framework CFNetwork -framework Network \
  -framework ServiceManagement -framework SystemConfiguration -framework LocalAuthentication \
  -lresolv "${swift_files[@]}" "$build_dir/NodexGoCore.o" \
  -o "$app_dir/Contents/MacOS/Bix"

echo '==> 组装 Bix.app'
cp "$root/apps/macos-native/Resources/Info.plist" "$app_dir/Contents/Info.plist"
marketing_version="$("$NODE_BINARY" -p 'require(process.argv[1]).bixVersion || "0.1.0"' "$root/apps/macos-native/Resources/version.json" 2>/dev/null || echo 0.1.0)"
build_version="$("$NODE_BINARY" -p 'require(process.argv[1]).bixBuild || "1"' "$root/apps/macos-native/Resources/version.json" 2>/dev/null || echo 1)"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $marketing_version" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_version" "$app_dir/Contents/Info.plist"
printf 'APPL????' > "$app_dir/Contents/PkgInfo"
icon_set="$root/apps/macos-native/Resources/MenuBar"
cp "$icon_set/nodex.png" "$app_dir/Contents/Resources/nodex.png"
cp "$icon_set/nodex@2x.png" "$app_dir/Contents/Resources/nodex@2x.png"

app_icon_master="$root/apps/macos-native/Resources/AppIcon-1024.png"
if [[ -f "$app_icon_master" ]]; then
  iconset="$build_dir/AppIcon.iconset"
  rm -rf -- "$iconset"
  mkdir -p "$iconset"
  make_icon() { sips -z "$1" "$1" "$app_icon_master" --out "$iconset/$2" >/dev/null; }
  make_icon 16 icon_16x16.png
  make_icon 32 icon_16x16@2x.png
  make_icon 32 icon_32x32.png
  make_icon 64 icon_32x32@2x.png
  make_icon 128 icon_128x128.png
  make_icon 256 icon_128x128@2x.png
  make_icon 256 icon_256x256.png
  make_icon 512 icon_256x256@2x.png
  make_icon 512 icon_512x512.png
  cp "$app_icon_master" "$iconset/icon_512x512@2x.png"
  iconutil -c icns "$iconset" -o "$app_dir/Contents/Resources/AppIcon.icns"
else
  fail '未找到原生 AppIcon 主图'
fi

echo '==> 构建 macOS 助手'
helper_dir="$build_dir/helpers"
mkdir -p "$helper_dir"
(
  cd "$root/native/core-adapter"
  go build -trimpath -ldflags='-s -w' -o "$helper_dir/nodex-mactun" ./cmd/nodex-mactun
  # 应用内更新安装助手暂未接入 UI（设置页仅检查更新 + 打开发布页），默认不构建/不进包；
  # 将来接入时设 BIX_ENABLE_UPDATE_HELPER=1 恢复构建与签名。
  if [[ "${BIX_ENABLE_UPDATE_HELPER:-0}" == "1" ]]; then
    go build -trimpath -ldflags='-s -w' -o "$helper_dir/nodex-updater" ./cmd/nodex-macupdate
  fi
)
install -m 755 "$helper_dir/nodex-mactun" "$app_dir/Contents/MacOS/nodex-mactun"
if [[ "${BIX_ENABLE_UPDATE_HELPER:-0}" == "1" ]]; then
  install -m 755 "$helper_dir/nodex-updater" "$app_dir/Contents/MacOS/nodex-updater"
fi

helper_revision="$(tr -d '\r\n' < "$root/native/core-adapter/internal/mactun/revision")"
helper_identifier="${bundle_id}.mactun.v${helper_revision}"
echo '==> 使用本地/CI 证书签名'
security unlock-keychain -p "$(cat "$sign_pass_file")" "$sign_keychain" >/dev/null
codesign --force --sign "$sign_identity" --keychain "$sign_keychain" --timestamp=none \
  --identifier "$helper_identifier" "$app_dir/Contents/MacOS/nodex-mactun"
if [[ "${BIX_ENABLE_UPDATE_HELPER:-0}" == "1" ]]; then
  codesign --force --sign "$sign_identity" --keychain "$sign_keychain" --timestamp=none \
    --identifier "${bundle_id}.updater" "$app_dir/Contents/MacOS/nodex-updater"
fi
codesign --force --sign "$sign_identity" --keychain "$sign_keychain" --timestamp=none "$app_dir"
codesign --verify --strict --deep "$app_dir"
codesign --verify --strict -R="identifier \"$bundle_id\" and certificate leaf = H\"$sign_identity\"" "$app_dir"
codesign --verify --strict -R="identifier \"$helper_identifier\" and certificate leaf = H\"$sign_identity\"" "$app_dir/Contents/MacOS/nodex-mactun"
if [[ "${BIX_ENABLE_UPDATE_HELPER:-0}" == "1" ]]; then
  codesign --verify --strict -R="identifier \"${bundle_id}.updater\" and certificate leaf = H\"$sign_identity\"" "$app_dir/Contents/MacOS/nodex-updater"
fi
echo "签名校验通过：$sign_identity"

echo '==> 打包 Bix DMG'
output_dir="$root/.cache/macos-packages"
payload_dir="$cache/dmg-root"
rm -rf -- "$payload_dir"
mkdir -p "$output_dir" "$payload_dir"
ditto "$app_dir" "$payload_dir/Bix.app"
ln -s /Applications "$payload_dir/Applications"
final="$output_dir/bix-macos-$arch.dmg"
rm -f -- "$final"
TMPDIR=/private/tmp hdiutil create -srcfolder "$payload_dir" -format UDZO -volname "Bix" -size 160m -ov "$final" >/dev/null
rm -rf -- "$payload_dir"
printf '%s\n' "$final"

# 发布构建（--release）同步 Homebrew cask 的版本号与本次 DMG 的校验和；
# cask 只有在这个 DMG 发布到 GitHub Release 之后才能提交并推送，否则 brew 用户会校验失败。
# 测试构建不动 cask，避免把未发布的校验和误推上去。
cask_file="$root/Casks/bix.rb"
if [[ "$release" == "1" ]]; then
  [[ -f "$cask_file" ]] || fail "未找到 ${cask_file}，无法同步 cask"
  dmg_sha="$(shasum -a 256 "$final" | awk '{print $1}')"
  sed -i '' -E "s|^  version \".*\"|  version \"${marketing_version}\"|; s|^  sha256 \".*\"|  sha256 \"${dmg_sha}\"|" "$cask_file"
  echo "==> 已同步 Casks/bix.rb：version ${marketing_version}，sha256 ${dmg_sha}"
  echo "    注意：只有把这个 DMG 发布到 GitHub Release 之后，才能提交并推送 cask"
else
  echo "==> 测试构建：未同步 Casks/bix.rb（发布构建请加 --release）"
fi
