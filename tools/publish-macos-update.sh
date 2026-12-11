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
VERSION="$1"
DMG="$2"
# Each macOS build gets its own release, so a DMG is never filed under a
# release whose tag belongs to a HarmonyOS version (v1.2.0 etc.). Override
# with OD_RELEASE_TAG when re-publishing an older build.
RELEASE_TAG="${OD_RELEASE_TAG:-macos-$VERSION}"
[ -f "$DMG" ] || { echo "DMG 不存在：$DMG" >&2; exit 3; }
[ -f "$SIGN_DIR/ed25519_seed.b64" ] || { echo "缺少 EdDSA 私钥：$SIGN_DIR/ed25519_seed.b64" >&2; exit 3; }
[ -x "$SIGN_TOOL" ] || { echo "缺少签名工具，先跑 setup-sparkle.sh" >&2; exit 3; }

NAME="$(basename "$DMG")"
DOWNLOAD_URL="https://github.com/mengyuefeitian/opendisplay-harmony/releases/download/$RELEASE_TAG/$NAME"
LENGTH="$(stat -f %z "$DMG")"
SIG="$("$SIGN_TOOL" --ed-key-file "$SIGN_DIR/ed25519_seed.b64" -p "$DMG")"
PUBKEY="$(cat "$SIGN_DIR/ed25519_pub.txt")"
PUBDATE="$(date -u '+%a, %d %b %Y %H:%M:%S +0000')"

echo "==> 版本 $VERSION"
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
      <sparkle:version>$VERSION</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <pubDate>$PUBDATE</pubDate>
      <description xml:lang="en"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>Same code as 1.32.5 with the version number bumped, so an installed 1.32.5 can exercise the self-hosted update path end to end. What it fixes: the menu-bar panel and the update alert no longer hide each other — the update dialog always comes to the front, and the menu-bar icon keeps working after switching "Show app in" between Dock and menu bar. Also includes HDC transport for HarmonyOS (USB and WiFi), the stable local signing identity, and the screen-lock capture recovery fix.</p>
      ]]></description>
      <description xml:lang="zh-Hans"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>代码与 1.32.5 相同，仅提升版本号，便于已安装 1.32.5 的机器完整验证一次自动更新。修复内容：菜单栏面板与更新弹窗不再互相遮挡，检查更新的弹窗永远浮在最前面；「App 显示于」在程序坞与菜单栏之间来回切换后，菜单栏图标也照样点得开。另含鸿蒙 HDC 传输（USB 与 WiFi）、稳定自签名身份，以及锁屏后画面冻结的修复。</p>
      ]]></description>
      <description xml:lang="ko"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>1.32.5와 코드가 같고 버전 번호만 올린 빌드로, 1.32.5가 설치된 기기에서 자체 호스팅 자동 업데이트 경로를 끝까지 검증하기 위한 것입니다. 수정 내용: 메뉴 막대 패널과 업데이트 대화상자가 더 이상 서로를 가리지 않으며, 업데이트 창은 항상 맨 앞에 표시되고, "앱 표시 위치"를 Dock과 메뉴 막대 사이에서 바꾼 뒤에도 메뉴 막대 아이콘이 정상 동작합니다. HarmonyOS HDC 전송(USB 및 WiFi), 안정적인 자체 서명 신원, 화면 잠금 후 화면 정지 수정도 포함되어 있습니다.</p>
      ]]></description>
      <description xml:lang="ja"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>1.32.5 とコードは同じでバージョン番号だけを上げたビルドです。1.32.5 をインストール済みの環境で自ホスト自動アップデートの経路を最後まで検証するためのものです。修正内容：メニューバーパネルとアップデートダイアログが互いに隠れなくなり、アップデート画面は常に最前面に表示され、「アプリの表示先」を Dock とメニューバーで切り替えた後もメニューバーのアイコンが正常に動きます。HarmonyOS の HDC 転送（USB / WiFi）、安定した自己署名 ID、画面ロック後の描画停止の修正も含みます。</p>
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
