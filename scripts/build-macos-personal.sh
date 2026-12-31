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
export PATH="$HOME/go-toolchain/bin:$root/.cache/go-toolchain/bin:$PATH"

if [[ $# -eq 0 ]]; then set -- --arch arm64; fi
exec bash "$root/scripts/build-macos-native.sh" "$@"
