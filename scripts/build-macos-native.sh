#!/usr/bin/env bash
set -euo pipefail

# 构建纯原生 macOS 客户端（阶段 1：原生菜单栏与基础状态窗口）。
# 与旧 React Native 宿主的构建完全独立：不经过 CocoaPods、不修改 Nodex.xcodeproj。
# 用法：bash scripts/build-macos-native.sh --arch arm64 [--skip-core-build] [--unsigned]
# 默认产出：.cache/macos-packages/nodex-native-macos-<arch>-unsigned.dmg

usage() {
  cat <<'EOF'
用法：bash scripts/build-macos-native.sh [--arch arm64|amd64] [--skip-core-build] [--unsigned]
  --skip-core-build  复用已存在的 native/core-adapter/build/macos/NodexCore.xcframework（仅限已构建过内核的环境）
  --unsigned         本脚本固定产出 ad-hoc 签名（未使用发布证书）的检查包，参数仅为与旧脚本调用习惯保持一致
EOF
}

fail() { printf '%s\n' "$*" >&2; exit 1; }

arch=arm64
skip_core=false
while (($#)); do
  case "$1" in
    --arch)
      [[ $# -ge 2 ]] || fail '请提供目标架构：arm64 或 amd64。'
      case "$2" in arm64|amd64) arch="$2" ;; *) fail '支持的架构为 arm64 或 amd64。' ;; esac
      shift 2
      ;;
    --skip-core-build) skip_core=true; shift ;;
    --unsigned) shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ "$(uname -s)" == Darwin ]] || fail '原生 macOS 应用需要在 macOS 上构建。'
root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$root"

for tool in node swiftc clang xcrun go lipo ditto hdiutil codesign iconutil sips; do
  command -v "$tool" >/dev/null || fail "缺少构建工具 $tool。"
done

case "$arch" in
  arm64) swift_target=arm64; goarch=arm64; xcode_arch=arm64 ;;
  amd64) swift_target=x86_64; goarch=amd64; xcode_arch=x86_64 ;;
esac

cache="$root/.cache/macos-native/$arch"
mkdir -p "$cache"
build_dir="$cache/build"
app_dir="$cache/Nodex.app"
rm -rf -- "$build_dir" "$app_dir"
mkdir -p "$build_dir" "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
min_version=14.0
export NODE_BINARY="${NODE_BINARY:-$(command -v node)}"
personal_identity="${NODEX_NATIVE_SIGN_IDENTITY:-}"
personal_keychain="${NODEX_NATIVE_SIGN_KEYCHAIN:-}"
shared="$root/apps/mobile/ios/SharedApple"

if [[ -n "$personal_identity" ]]; then
  # 1-2（个人自用）只使用命令行工具：Go c-archive + 极简 ObjC 桥接，不依赖完整 Xcode/gomobile。
  echo '==> 构建个人自用内核 c-archive（无需完整 Xcode）'
  export GOWORK=off GOOS=darwin GOARCH="$goarch" CGO_ENABLED=1
  export CC CGO_CFLAGS CGO_LDFLAGS
  CC="$(xcrun --sdk macosx -f clang)"
  CGO_CFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
  CGO_LDFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
  (
    cd "$root/native/core-adapter"
    "$NODE_BINARY" scripts/prepare-mihomo.mjs
    "$NODE_BINARY" scripts/prepare-geo.mjs
    go build -trimpath -buildmode=c-archive -tags 'with_gvisor nodex_geo_bundle' \
      -o "$build_dir/libNodexPersonal.a" ./personalbind
  )
  echo '==> 编译个人原生桥接'
  clang -c -fobjc-arc -fmodules -fmodules-cache-path="$build_dir/module-cache" -mmacosx-version-min="$min_version" -arch "$xcode_arch" \
    -I "$shared" -I "$build_dir" \
    "$root/apps/macos-native/Personal/NodexGoCorePersonal.m" -o "$build_dir/NodexGoCore.o"
else
  # 1. Go 内核 xcframework（与旧宿主共用同一份构建脚本和产物路径）
  xcframework="$root/native/core-adapter/build/macos/NodexCore.xcframework"
  if [[ "$skip_core" == false ]]; then
    echo '==> 构建 NodexCore.xcframework（macOS）'
    NODEX_APPLE_TARGETS=macos NODEX_APPLE_OUTPUT="$xcframework" bash native/core-adapter/scripts/build-apple.sh
  fi
  [[ -f "$xcframework/Info.plist" ]] || fail "未找到内核框架：$xcframework"
  slice="$(find "$xcframework" -maxdepth 1 -type d -name 'macos-*' | head -1)"
  [[ -n "$slice" && -d "$slice/NodexCore.framework" ]] || fail "内核框架缺少 macOS 切片：$xcframework"

  # 2. 编译 Go 封装（ObjC）
  echo '==> 编译原生桥接'
  clang -c -fobjc-arc -fmodules -mmacosx-version-min="$min_version" -arch "$xcode_arch" \
    -I "$shared" -F "$slice" \
    "$shared/NodexGoCore.m" -o "$build_dir/NodexGoCore.o"
fi

# 3. 编译并链接纯 Swift 客户端（复用 NodexApple 原生内核控制器与安全存储）
# 原生版不使用 WebKit（账号登录为原生 URLSession，不加载网页），因此不链接 WebKit.framework 以降低占用。
echo '==> 编译 Nodex 原生客户端'
swift_files=(
  "$shared/NodexShared.swift"
  "$shared/NodexRuntime.swift"
  "$shared/NodexVPN.swift"
  "$root/apps/macos/macos/Nodex-macOS/NodexDesktopController.swift"
)
for file in "$root"/apps/macos-native/Sources/*.swift; do swift_files+=("$file"); done
link_args=()
if [[ -n "$personal_identity" ]]; then
  link_args=("$build_dir/libNodexPersonal.a" -framework CoreFoundation)
else
  link_args=(-F "$slice" -framework NodexCore)
fi
swiftc -O -parse-as-library -swift-version 5 \
  -target "$swift_target-apple-macos$min_version" -sdk "$sdk" \
  -module-cache-path "$cache/module-cache" \
  -DNODEX_STANDALONE_TUN \
  -I "$shared" -import-objc-header "$root/apps/macos-native/Sources/NodexNative-Bridging-Header.h" \
  "${link_args[@]}" \
  -framework Foundation -framework AppKit -framework SwiftUI -framework Combine \
  -framework Security -framework CryptoKit -framework CFNetwork -framework Network \
  -framework ServiceManagement -framework SystemConfiguration \
  -lresolv \
  "${swift_files[@]}" "$build_dir/NodexGoCore.o" \
  -o "$app_dir/Contents/MacOS/Nodex"

# 4. 组装 .app：Info.plist、版本号、菜单栏图标与独立 TUN 助手
echo '==> 组装 Nodex.app'
cp "$root/apps/macos-native/Resources/Info.plist" "$app_dir/Contents/Info.plist"
if [[ -n "$personal_identity" ]]; then
  bundle_id="${NODEX_NATIVE_BUNDLE_ID:-app.nodex.client.macos}"
  [[ "$bundle_id" == "app.nodex.client.macos" ]] || fail '个人签名构建的 Bundle ID 必须与 helper 信任的 HostID 一致：app.nodex.client.macos'
else
  bundle_id="${NODEX_NATIVE_BUNDLE_ID:-app.nodex.client.macos.native}"
fi
marketing_version="$("$NODE_BINARY" -p 'require(process.argv[1]).storeVersion || "0.1.0"' "$root/native/core-adapter/release/version.json" 2>/dev/null || echo 0.1.0)"
build_version="$("$NODE_BINARY" -p 'require(process.argv[1]).appleBuild || "1"' "$root/native/core-adapter/release/version.json" 2>/dev/null || echo 1)"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $marketing_version" "$app_dir/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_version" "$app_dir/Contents/Info.plist"
printf 'APPL????' > "$app_dir/Contents/PkgInfo"
icon_set="$root/apps/macos/macos/Nodex-macOS/Assets.xcassets/NodexMenuBar.imageset"
cp "$icon_set/nodex.png" "$app_dir/Contents/Resources/nodex.png"
cp "$icon_set/nodex@2x.png" "$app_dir/Contents/Resources/nodex@2x.png"

# 应用图标：使用原生黑白 Nodex 图标（复刻 App 内左上角标记），从 1024 主图生成全部 iconset 尺寸。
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
  echo "警告：未找到原生 AppIcon 主图，安装包将使用系统默认图标" >&2
fi

# 独立 TUN 助手与更新助手：旧宿主归档时由 build-tun-helper.sh 生成，这里按相同方式编译。
echo '==> 构建 macOS 助手'
helper_dir="$build_dir/helpers"
mkdir -p "$helper_dir"
go_toolchain="$(command -v go)"
clang_bin="$(xcrun --sdk macosx -f clang)"
(
  cd "$root/native/core-adapter"
  export GOWORK=off GOOS=darwin GOARCH="$goarch" CGO_ENABLED=1
  export CC="$clang_bin"
  export CGO_CFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
  export CGO_LDFLAGS="-arch $xcode_arch -mmacosx-version-min=$min_version -isysroot $sdk"
  "$go_toolchain" build -trimpath -ldflags='-s -w' -o "$helper_dir/nodex-mactun" ./cmd/nodex-mactun
  "$go_toolchain" build -trimpath -ldflags='-s -w' -o "$helper_dir/nodex-updater" ./cmd/nodex-macupdate
)
install -m 755 "$helper_dir/nodex-mactun" "$app_dir/Contents/MacOS/nodex-mactun"
install -m 755 "$helper_dir/nodex-updater" "$app_dir/Contents/MacOS/nodex-updater"

# 5. 签名：个人自用分支可使用自己的本地证书；未提供时仍为 ad-hoc 未签名检查包
helper_revision="$(tr -d '\r\n' < "$root/native/core-adapter/internal/mactun/revision")"
if [[ -n "$personal_identity" ]]; then
  [[ "$personal_identity" =~ ^[0-9A-Fa-f]{40}$ ]] || fail '个人签名证书 SHA-1 指纹无效'
  [[ -n "$personal_keychain" && -f "$personal_keychain" ]] || fail '未找到个人签名钥匙串，请先运行 scripts/setup-macos-personal-signing.sh'
  if [[ -n "${NODEX_NATIVE_SIGN_KEYCHAIN_PASSWORD_FILE:-}" ]]; then
    security unlock-keychain -p "$(cat "$NODEX_NATIVE_SIGN_KEYCHAIN_PASSWORD_FILE")" "$personal_keychain" >/dev/null
  fi
  codesign --force --sign "$personal_identity" --keychain "$personal_keychain" --timestamp=none \
    --identifier "app.nodex.client.macos.mactun.v$helper_revision" "$app_dir/Contents/MacOS/nodex-mactun"
  codesign --force --sign "$personal_identity" --keychain "$personal_keychain" --timestamp=none \
    --identifier "app.nodex.client.macos.updater" "$app_dir/Contents/MacOS/nodex-updater"
  codesign --force --sign "$personal_identity" --keychain "$personal_keychain" --timestamp=none "$app_dir"
  codesign --verify --strict --deep "$app_dir"
  codesign --verify --strict -R="identifier \"app.nodex.client.macos\" and certificate leaf = H\"$personal_identity\"" "$app_dir"
  codesign --verify --strict -R="identifier \"app.nodex.client.macos.mactun.v$helper_revision\" and certificate leaf = H\"$personal_identity\"" "$app_dir/Contents/MacOS/nodex-mactun"
  echo "个人签名校验通过：$personal_identity"
else
  codesign --force --sign - --timestamp=none "$app_dir/Contents/MacOS/nodex-mactun"
  codesign --force --sign - --timestamp=none "$app_dir/Contents/MacOS/nodex-updater"
  codesign --force --deep --sign - --timestamp=none "$app_dir"
  codesign --verify --strict --deep "$app_dir"
fi

# 6. 打包：个人自用分支输出 zip（不依赖 DMG 挂载/磁盘镜像权限），其余仍生成 DMG
if [[ -n "$personal_identity" ]]; then
  echo '==> 打包个人自用 App'
  output_dir="$root/.cache/macos-packages"
  mkdir -p "$output_dir"
  final="$output_dir/nodex-personal-macos-$arch.zip"
  rm -f -- "$final"
  ditto -c -k --keepParent "$app_dir" "$final"
  printf '%s\n' "$final"
  exit 0
fi

# 6. 打包 DMG
echo '==> 生成 DMG'

echo '==> 生成 DMG'
payload="$cache/payload"
rm -rf -- "$payload"
mkdir -p "$payload"
ditto "$app_dir" "$payload/Nodex.app"
ln -s /Applications "$payload/Applications"
payload_kib="$(du -sk "$payload" | cut -f1)"
image_size_mib=$(((payload_kib + 1023) / 1024 + 128))
if [[ -n "$personal_identity" ]]; then
  package_name="nodex-personal-macos-$arch.dmg"
  volume_name='Nodex 个人签名自用版'
else
  package_name="nodex-native-macos-$arch-unsigned.dmg"
  volume_name='Nodex 原生版（未签名）'
fi
image="$cache/$package_name"
rm -f -- "$image"
hdiutil create -size "${image_size_mib}m" -format UDZO -volname "$volume_name" -srcfolder "$payload" "$image" >/dev/null
output_dir="$root/.cache/macos-packages"
mkdir -p "$output_dir"
final="$output_dir/$package_name"
mv -f -- "$image" "$final"
printf '%s\n' "$final"
