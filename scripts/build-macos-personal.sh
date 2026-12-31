#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
env_file="$HOME/Library/Application Support/NodexPersonalSigning/sign-env.sh"
[[ -f "$env_file" ]] || { echo "请先手动运行一次：bash scripts/setup-macos-personal-signing.sh" >&2; exit 1; }
# shellcheck disable=SC1090
source "$env_file"
export NODEX_NATIVE_SIGN_IDENTITY="$NODEX_PERSONAL_SIGN_IDENTITY"
export NODEX_NATIVE_SIGN_KEYCHAIN="$NODEX_PERSONAL_SIGN_KEYCHAIN"
export NODEX_NATIVE_SIGN_KEYCHAIN_PASSWORD_FILE="$NODEX_PERSONAL_SIGN_KEYCHAIN_PASSWORD_FILE"
export NODEX_NATIVE_BUNDLE_ID="app.nodex.client.macos"
export PATH="$root/.cache/go-toolchain/bin:$HOME/go-toolchain/bin:$PATH"
# 自用构建的 Go 缓存全部留在仓库 .cache 中，避免写入 HOME 或改动系统目录。
export GOPATH="$root/.cache/go"
export GOMODCACHE="$root/.cache/go/pkg/mod"
export GOCACHE="$root/.cache/go-build"
export GOTMPDIR="$root/.cache/go-tmp"
export GOENV=off
export TMPDIR="$root/.cache/tmp"
mkdir -p "$GOPATH" "$GOMODCACHE" "$GOCACHE" "$GOTMPDIR" "$TMPDIR"

if [[ $# -eq 0 ]]; then set -- --arch arm64; fi
exec bash "$root/scripts/build-macos-native.sh" "$@"
