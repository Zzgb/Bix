#!/usr/bin/env bash
set -euo pipefail

# 为本机开发版生成专用代码签名证书与独立钥匙串，并把 helper 信任指纹写入当前分支。
# 仅用于本地开发构建；不要把生成的私钥、p12、密码文件上传到公开仓库。
root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
dir="$HOME/Library/Application Support/BixSigning"
mkdir -p "$dir"
chmod 700 "$dir"
cd "$dir"

if [[ ! -f cert-file && ! -f key-file ]]; then
  cat > openssl.cnf <<'EOF'
[ req ]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no
[ dn ]
CN = Bix Personal Signing
O = Bix
[ v3_codesign ]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
EOF
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -keyout key-file -out cert-file -config openssl.cnf >/dev/null 2>&1
  chmod 600 key-file cert-file
fi

sha1="$(/usr/bin/openssl x509 -in cert-file -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'a-f' 'A-F')"
[[ "$sha1" =~ ^[0-9A-F]{40}$ ]] || { echo "无法读取自签证书指纹" >&2; exit 1; }

p12pass="$(/usr/bin/openssl rand -hex 24)"
printf '%s' "$p12pass" > p12pass-file
chmod 600 p12pass-file
rm -f identity.p12
/usr/bin/openssl pkcs12 -export -inkey key-file -in cert-file -name "Bix Personal Signing" \
  -out identity.p12 -passout "pass:$p12pass" >/dev/null 2>&1
chmod 600 identity.p12

rm -rf signing.keychain-db
kcpass="$(/usr/bin/openssl rand -hex 24)"
printf '%s' "$kcpass" > keychainpass-file
chmod 600 keychainpass-file
security create-keychain -p "$kcpass" "$dir/signing.keychain-db"
security set-keychain-settings -lut 21600 "$dir/signing.keychain-db"
security unlock-keychain -p "$kcpass" "$dir/signing.keychain-db"
security import identity.p12 -k "$dir/signing.keychain-db" -P "$p12pass" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kcpass" "$dir/signing.keychain-db" >/dev/null 2>&1 || true

cat > sign-env.sh <<EOF
export NODEX_LOCAL_SIGN_DIR='$dir'
export NODEX_LOCAL_SIGN_IDENTITY='$sha1'
export NODEX_LOCAL_SIGN_KEYCHAIN='$dir/signing.keychain-db'
export NODEX_LOCAL_SIGN_KEYCHAIN_PASSWORD_FILE='$dir/keychainpass-file'
EOF
chmod 600 sign-env.sh

printf '%s\n' "$sha1" > "$root/native/core-adapter/internal/mactun/signer.sha1"
# 删除旧的 Nodex 自用证书目录（仅删除旧名称的签名材料，不触碰其他数据）。
old_dir="$HOME/Library/Application Support/NodexPersonalSigning"
if [[ -d "$old_dir" && "$old_dir" != "$dir" ]]; then rm -rf -- "$old_dir"; fi
echo "已生成 Bix 签名证书：$sha1"
echo "独立钥匙串：$dir/signing.keychain-db"
echo "已更新个人分支的 helper 信任指纹：$root/native/core-adapter/internal/mactun/signer.sha1"
echo "下一步：bash scripts/build-macos-local.sh"
