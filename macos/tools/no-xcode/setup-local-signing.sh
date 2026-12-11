#!/bin/zsh
# 本地开发专用：创建一个「只属于这个 clone」的代码签名身份。
#
# 为什么需要：ad-hoc 签名（codesign --sign -）的 designated requirement 是
#   cdhash H"...."
# 每次重建 cdhash 都变，macOS 的 TCC 授权（屏幕录制）立刻作废，于是每次都要重新勾。
# 用固定身份签名后 DR 变成
#   identifier "com.peetzweg.opensidecar.mac.debug" and certificate leaf = H"...."
# 只要证书不变、bundle id 不变，重建多少次都认同一份授权。
#
# 这个身份只放在 macos/.local-signing/ 里（独立的 keychain 文件，不进你的登录钥匙串，
# 不进 App 的凭据存储，也不进 git）。上游发布签名仍然是维护者的 Developer ID，
# 跟这里完全无关 —— 这里只是让本地反复调试不用反复勾授权。
#
#   macos/tools/no-xcode/setup-local-signing.sh
#   macos/tools/no-xcode/build.sh --stable-id
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
DIR="$MACOS_DIR/.local-signing"
KC="$DIR/signing.keychain-db"
CERT="$DIR/cert.pem"
ID_FILE="$DIR/id.txt"
PASS_FILE="$DIR/pass.txt"

if [ -f "$ID_FILE" ] && [ -f "$KC" ]; then
  echo "已存在本地签名身份：$(cat "$ID_FILE")"
  echo "要重建就先删掉 $DIR"
  exit 0
fi

mkdir -p "$DIR"
chmod 700 "$DIR"
umask 077

# 密码只是一个本地钥匙串的解锁口令，随机生成后存在同目录，权限 600。
PASS="$(openssl rand -hex 16)"
printf '%s' "$PASS" > "$PASS_FILE"

echo "==> 1/3 生成自签证书"
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$DIR/key.pem" -out "$CERT" -days 3650 \
  -subj "/CN=OpenDisplay Local Dev/C=CN" \
  -addext "extendedKeyUsage=critical,codeSigning" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "basicConstraints=critical,CA:false" 2>/dev/null

echo "==> 2/3 导入独立钥匙串（不碰登录钥匙串）"
# OpenSSL 3 默认的 PKCS12 MAC 算法 macOS 的 security 不认，必须 -legacy
openssl pkcs12 -export -legacy -inkey "$DIR/key.pem" -in "$CERT" \
  -out "$DIR/id.p12" -passout "pass:$PASS" -name "OpenDisplay Local Dev" 2>/dev/null
security create-keychain -p "$PASS" "$KC"
security unlock-keychain -p "$PASS" "$KC"
security import "$DIR/id.p12" -k "$KC" -P "$PASS" \
  -T /usr/bin/codesign -T /usr/bin/security -A >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KC" >/dev/null 2>&1 || true
rm -f "$DIR/id.p12" "$DIR/key.pem"

echo "==> 3/3 记录证书指纹"
CERT_SHA1="$(openssl x509 -in "$CERT" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g' | tr 'A-Z' 'a-z')"
printf '%s' "$CERT_SHA1" > "$ID_FILE"

echo
echo "完成：$DIR"
echo "  证书指纹 $CERT_SHA1"
echo "  构建时用：$HERE/build.sh --stable-id"
echo
echo "第一次用 --stable-id 构建后，去「系统设置 → 隐私与安全性 → 屏幕录制」勾一次，"
echo "之后重建不用再勾。切回 ad-hoc（build.sh 不带参数）会让这份授权失效。"
echo "清空 TCC 旧记录：tccutil reset ScreenCapture com.peetzweg.opensidecar.mac.debug"
