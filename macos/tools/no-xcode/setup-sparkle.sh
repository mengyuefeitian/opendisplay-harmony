#!/bin/zsh
# 下载并解出 Sparkle 框架到本地 .sparkle/（不进 git）。
# 与 setup-local-signing.sh 同思路：16MB 二进制是本机工具链，不是项目源码。
# 更新用的 EdDSA 私钥在 .local-signing/ed25519_seed.b64，绝不进钥匙串、不进 git。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
SPARKLE_DIR="$MACOS_DIR/.sparkle"
VERSION="${OD_SPARKLE_VERSION:-2.10.1}"

if [ -d "$SPARKLE_DIR/Sparkle.framework" ]; then
  echo "Sparkle 框架已存在：$SPARKLE_DIR/Sparkle.framework"
  echo "要升级版本就先删掉 $SPARKLE_DIR"
  exit 0
fi

mkdir -p "$SPARKLE_DIR"
cd "$SPARKLE_DIR"
ARCHIVE="Sparkle-$VERSION.tar.xz"

echo "==> 下载 Sparkle $VERSION"
gh release download "$VERSION" --repo sparkle-project/Sparkle --pattern "$ARCHIVE"

echo "==> 解出框架与签名工具"
tar -xf "$ARCHIVE" Sparkle.framework bin/sign_update bin/generate_appcast
rm -f "$ARCHIVE"

echo "完成：$SPARKLE_DIR/Sparkle.framework"
echo "    签名工具：$SPARKLE_DIR/bin/sign_update"
echo "下一步：bash tools/no-xcode/build.sh --sparkle"
