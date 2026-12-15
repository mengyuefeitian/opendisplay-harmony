#!/bin/zsh
# 生成自托管 Sparkle 更新源 appcast.xml（从本项目 GitHub Pages 提供）。
#
#   zsh tools/publish-macos-update.sh <version> <dmg-path>
#   zsh tools/publish-macos-update.sh 1.32.3 macos/build/dmg/OpenDisplay-Dev-1.32.3-arm64.dmg
#
# 前置：
#   1. DMG 已由 macos/tools/no-xcode/package-dmg.sh --build --sparkle 打出（含真 Sparkle 框架）
#   2. DMG 已上传到本项目 GitHub Release（拿到稳定下载 URL）
#   3. EdDSA 私钥在 macos/.local-signing/ed25519_seed.b64（不进 git、不进钥匙串）
#
# 产物：docs/appcast.xml —— 提交后由 GitHub Pages 在
#   https://mengyuefeitian.github.io/opendisplay-harmony/appcast.xml 提供。
# App 的 Info.plist SUFeedURL 必须指向这个地址。
set -euo pipefail

ROOT="${0:A:h:h}"
SIGN_DIR="$ROOT/macos/.local-signing"
SIGN_TOOL="$ROOT/macos/.sparkle/bin/sign_update"
FEED_URL="${OD_FEED_URL:-https://mengyuefeitian.github.io/opendisplay-harmony/appcast.xml}"

if [ "$#" -lt 2 ]; then
  echo "用法：$0 <version> <dmg-path>   （OD_RELEASE_TAG 可覆盖默认 tag）" >&2
  exit 2
fi
# 发布命名约定（2026-12-11 起）：tag 与标题都用 MacOS-V<version> /
# Harmony-V<version>，标题只写版本号，不写功能描述。历史 tag（macos-1.32.6、
# v1.2.0）不重命名 —— tag 是下载 URL 的一部分，改名等于把已经发出去的
# appcast linkage 全部作废。老版本回填时用 OD_RELEASE_TAG 指回旧 tag。
VERSION="$1"
DMG="$2"
# Sparkle compares <sparkle:version> against the *running app's CFBundleVersion*,
# not against CFBundleShortVersionString. Writing the marketing version there
# ("1.32.6" vs build "6") makes Sparkle think the installed build is newer and
# it reports "you're up to date" instead of offering the update. Always emit the
# build number, exactly as in Info.plist.
BUILD="$(sed -n 's/.*CFBundleVersion<\/key><string>\([^<]*\)<\/string>.*/\1/p' "$ROOT/macos/tools/no-xcode/build.sh" | head -1)"
[ -n "$BUILD" ] || { echo "无法从 build.sh 读取 CFBundleVersion" >&2; exit 3; }
# Releases normally keep one platform each, but a macOS DMG can be filed into
# an existing HarmonyOS release when explicitly requested (OD_RELEASE_TAG=v1.2.1);
# the feed URL always follows the release that actually holds the asset.
RELEASE_TAG="${OD_RELEASE_TAG:-MacOS-V$VERSION}"
[ -f "$DMG" ] || { echo "DMG 不存在：$DMG" >&2; exit 3; }
[ -f "$SIGN_DIR/ed25519_seed.b64" ] || { echo "缺少 EdDSA 私钥：$SIGN_DIR/ed25519_seed.b64" >&2; exit 3; }
[ -x "$SIGN_TOOL" ] || { echo "缺少签名工具，先跑 setup-sparkle.sh" >&2; exit 3; }

NAME="$(basename "$DMG")"
DOWNLOAD_URL="https://github.com/mengyuefeitian/opendisplay-harmony/releases/download/$RELEASE_TAG/$NAME"
LENGTH="$(stat -f %z "$DMG")"
SIG="$("$SIGN_TOOL" --ed-key-file "$SIGN_DIR/ed25519_seed.b64" -p "$DMG")"
PUBKEY="$(cat "$SIGN_DIR/ed25519_pub.txt")"
PUBDATE="$(date -u '+%a, %d %b %Y %H:%M:%S +0000')"

echo "==> 版本 $VERSION (build $BUILD)"
echo "    下载：$DOWNLOAD_URL"
echo "    大小：$LENGTH"
echo "    签名：${SIG:0:24}..."

mkdir -p "$ROOT/docs"
cat > "$ROOT/docs/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>OpenDisplay Dev (macOS) 更新</title>
    <link>https://github.com/mengyuefeitian/opendisplay-harmony</link>
    <description>OpenDisplay macOS 客户端自托管更新源</description>
    <language>zh-Hans</language>
    <item>
      <title>OpenDisplay Dev $VERSION</title>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <pubDate>$PUBDATE</pubDate>
      <description xml:lang="en"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>Bundled hdc: the DMG now ships hdc and libusb_shared.dylib, so HarmonyOS USB works without installing DevEco Studio. Also brings upstream v1.33.0's input portal, letting a Mac share its mouse and keyboard with a receiving Mac over the direct cable.</p>
      ]]></description>
      <description xml:lang="zh-Hans"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>内置 hdc：DMG 自带 hdc 与 libusb_shared.dylib，不装 DevEco Studio 也能直接使用 HarmonyOS USB；同时并入上游 v1.33.0 的输入网关，Mac 之间可通过直连线缆共享鼠标键盘。</p>
      ]]></description>
      <description xml:lang="ko"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>hdc 내장: DMG에 hdc와 libusb_shared.dylib가 포함되어 DevEco Studio 없이도 HarmonyOS USB를 사용할 수 있습니다. 또한 업스트림 v1.33.0의 입력 포털이 포함되어 직결 케이블로 Mac 간 마우스와 키보드를 공유할 수 있습니다.</p>
      ]]></description>
      <description xml:lang="ja"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>hdc 同梱：DMG に hdc と libusb_shared.dylib を含めたため、DevEco Studio をインストールしなくても HarmonyOS USB を利用できます。あわせて上流 v1.33.0 の入力ポータルを取り込み、直結ケーブルで Mac 間のマウスとキーボードを共有できます。</p>
      ]]></description>
      <enclosure url="$DOWNLOAD_URL"
                 length="$LENGTH"
                 type="application/octet-stream"
                 sparkle:edSignature="$SIG"/>
    </item>
  </channel>
</rss>
XML

plutil -lint "$ROOT/docs/appcast.xml" >/dev/null 2>&1 || true
xmllint --noout "$ROOT/docs/appcast.xml" >/dev/null 2>&1 && echo "XML 格式有效" || echo "XML 校验跳过（xmllint 不可用）"

echo
echo "appcast 已生成：$ROOT/docs/appcast.xml"
echo "公钥：$PUBKEY"
echo
echo "下一步："
echo "  1. 确认 DMG 已上传到 $RELEASE_TAG"
echo "  2. 确认 GitHub Pages 从 docs/ 提供"
echo "  3. 提交 docs/appcast.xml"
