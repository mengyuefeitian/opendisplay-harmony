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
# Sparkle compares <sparkle:version> against the *running app's CFBundleVersion*,
# not against CFBundleShortVersionString. Writing the marketing version there
# ("1.32.6" vs build "6") makes Sparkle think the installed build is newer and
# it reports "you're up to date" instead of offering the update. Always emit the
# build number, exactly as in Info.plist.
BUILD="$(sed -n 's/.*CFBundleVersion<\/key><string>\([^<]*\)<\/string>.*/\1/p' "$ROOT/macos/tools/no-xcode/build.sh" | head -1)"
[ -n "$BUILD" ] || { echo "无法从 build.sh 读取 CFBundleVersion" >&2; exit 3; }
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
        <p>Updates no longer get stuck behind the menu-bar panel: the progress window and the "new version" alert stay in front and remain clickable. The menu-bar icon keeps opening its panel after switching "Show app in" between Dock and menu bar, and menu-bar mode no longer adds a Dock icon or a second identical window. This build also fixes the version marker in the update feed, which made the app report "you're up to date" while a newer build was published. Includes HDC transport for HarmonyOS (USB and WiFi), the stable local signing identity, and the screen-lock capture recovery fix.</p>
      ]]></description>
      <description xml:lang="zh-Hans"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>检查更新不再卡在菜单栏面板后面：更新进度与「发现新版本」窗口始终浮在最前，可以直接点击安装。菜单栏图标在「App 显示于」于程序坞与菜单栏之间来回切换后仍能正常打开面板，菜单栏模式下也不会多出 Dock 图标或第二个相同窗口。本版同时修正了更新源里的版本标识——此前会导致 App 明明有新版却提示「已是最新」。另含鸿蒙 HDC 传输（USB 与 WiFi）、稳定自签名身份，以及锁屏后画面冻结的修复。</p>
      ]]></description>
      <description xml:lang="ko"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>업데이트 확인이 더 이상 메뉴 막대 패널 뒤에 가려지지 않습니다. 진행 창과 "새 버전" 알림은 항상 맨 앞에 표시되고 바로 설치할 수 있습니다. "앱 표시 위치"를 Dock과 메뉴 막대 사이에서 바꾼 뒤에도 메뉴 막대 아이콘이 정상 동작하며, 메뉴 막대 모드에서 Dock 아이콘이나 똑같은 두 번째 창이 생기지 않습니다. 이 빌드는 업데이트 피드의 버전 표기도 고쳤습니다. 이전에는 새 빌드가 게시되어도 앱이 "최신 버전입니다"라고 잘못 표시했습니다. HarmonyOS HDC 전송(USB 및 WiFi), 안정적인 자체 서명 신원, 화면 잠금 후 화면 정지 수정도 포함되어 있습니다.</p>
      ]]></description>
      <description xml:lang="ja"><![CDATA[
        <h2>OpenDisplay Dev $VERSION</h2>
        <p>アップデート確認がメニューバーパネルの後ろに隠れなくなりました。進行ウィンドウと「新しいバージョン」の通知は常に最前面に表示され、そのままインストールできます。「アプリの表示先」を Dock とメニューバーで切り替えた後もメニューバーのアイコンが正常に動き、メニューバーモードで Dock アイコンや同じ二つ目のウィンドウが増えることもありません。このビルドでは更新フィードのバージョン表記も修正しました。以前は新しいビルドが公開されていても「最新バージョンです」と誤って表示していました。HarmonyOS の HDC 転送（USB / WiFi）、安定した自己署名 ID、画面ロック後の描画停止の修正も含みます。</p>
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
