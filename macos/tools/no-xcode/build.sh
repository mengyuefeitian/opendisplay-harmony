#!/bin/zsh
# 不装 Xcode，用命令行工具链（Command Line Tools）构建本地开发版 OpenDisplay。
#
#   macos/tools/no-xcode/build.sh              # 构建 + ad-hoc 签名
#   macos/tools/no-xcode/build.sh --open       # 构建完直接启动
#   macos/tools/no-xcode/build.sh --stable-id  # 用本地自签身份签名（屏幕录制授权跨重建保留）
#
# 产物：macos/build/OpenDisplay Dev.app
#
# 这个脚本和它的产物都是「本地开发脚手架」：只在你的 clone 里存在，
# 不进分支、不进 PR。上游发布版由维护者用 Developer ID 签名，与本脚本无关。
# 见 macos/.git/info/exclude。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
OUT="$MACOS_DIR/build"
APP="$OUT/OpenDisplay Dev.app"
BUNDLE_ID="${OD_BUNDLE_ID:-com.peetzweg.opensidecar.mac.debug}"

source "$HERE/env.sh"

OPEN_AFTER=0
STABLE_ID=0
SPARKLE_ENABLED=0
for arg in "$@"; do
  case "$arg" in
    --open) OPEN_AFTER=1 ;;
    --stable-id) STABLE_ID=1 ;;
    --sparkle) SPARKLE_ENABLED=1 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done
# 真 Sparkle 必须与稳定签名一起用：ad-hoc 每次 cdhash 变，更新校验不过。
if [ "$SPARKLE_ENABLED" = "1" ]; then STABLE_ID=1; fi

SDK="$(od_resolve_sdk)" || {
  echo "没有可用的 macOS SDK。可用：$(ls -1 "$OD_CLT_SDKS" 2>/dev/null | tr '\n' ' ')" >&2
  echo "用 OD_SDK=/path/to/MacOSXxx.sdk 指定一个能解析 SwiftUI 的。" >&2
  exit 2
}
TARGET="$(od_resolve_target)"
command -v swiftc >/dev/null || { echo "没有 swiftc：先 xcode-select --install" >&2; exit 2; }

mkdir -p "$OUT"
FILTER='target-arch-variant|SendableClosureCaptures|^ *[0-9]+ \||^ *\||^ *: *$|\[#Sendable|^$'

echo "==> 环境：SDK=$(basename "$SDK" .sdk)  target=$TARGET"

# ---- Sparkle：真实框架（本地自托管更新） ----
# 从 release 解出的 Sparkle.framework 放在 $MACOS_DIR/.sparkle/Sparkle.framework，
# 不进 git（16MB 二进制 + 更新工具）。用 setup-local-signing.sh 同一套思路：
# 这是一台开发机上的本地工具链，不是项目源码。
SPARKLE_DIR="$MACOS_DIR/.sparkle"
SPARKLE_FW="$SPARKLE_DIR/Sparkle.framework"
if [ "$SPARKLE_ENABLED" = "1" ] && [ ! -d "$SPARKLE_FW" ]; then
  echo "没有 Sparkle 框架。先跑：$HERE/setup-sparkle.sh" >&2
  exit 3
fi

echo "==> 1/4 编译 $([ "$SPARKLE_ENABLED" = "1" ] && echo '真实 Sparkle 框架' || echo 'Sparkle 存根（无更新能力）')"
if [ "$SPARKLE_ENABLED" = "1" ]; then
  SPARKLE_FLAGS=(-F "$SPARKLE_DIR" -framework Sparkle)
else
  rm -f "$OUT/Sparkle.swiftmodule" "$OUT/libSparkle.a"
  swiftc -emit-module -module-name Sparkle -swift-version 5 \
    -sdk "$SDK" -target "$TARGET" \
    -emit-module-path "$OUT/Sparkle.swiftmodule" \
    "$HERE/SparkleStub.swift" 2>&1 | grep -Ev "$FILTER" || true
  swiftc -emit-library -static -module-name Sparkle -swift-version 5 \
    -sdk "$SDK" -target "$TARGET" \
    -o "$OUT/libSparkle.a" "$HERE/SparkleStub.swift" 2>&1 | grep -Ev "$FILTER" || true
  [ -f "$OUT/libSparkle.a" ] || { echo "Sparkle 存根编译失败" >&2; exit 1; }
  SPARKLE_FLAGS=(-I "$OUT" -L "$OUT" -lSparkle)
fi

echo "==> 2/4 编译 OpenDisplay（$(ls -1 "$MACOS_DIR"/Mac/*.swift "$MACOS_DIR"/Shared/*.swift | wc -l | tr -d ' ') 个源文件）"
# @rpath 让运行时在 Contents/Frameworks 里找到嵌入的 Sparkle。
# 存根构建也加，指向同一位置（没有框架时无害）。
swiftc -o "$OUT/OpenDisplay" -swift-version 5 \
  -sdk "$SDK" -target "$TARGET" \
  "${SPARKLE_FLAGS[@]}" \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -import-objc-header "$MACOS_DIR/Mac/OpenSidecarMac-Bridging-Header.h" \
  -Xlinker -undefined -Xlinker dynamic_lookup \
  "$MACOS_DIR"/Mac/*.swift "$MACOS_DIR"/Shared/*.swift 2>&1 | grep -Ev "$FILTER" || true
[ -x "$OUT/OpenDisplay" ] || { echo "编译失败：没有产出可执行文件" >&2; exit 1; }

echo "==> 3/4 组装 app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$OUT/OpenDisplay" "$APP/Contents/MacOS/OpenDisplay"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>OpenDisplay</string>
	<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
	<key>CFBundleName</key><string>OpenDisplay Dev</string>
	<key>CFBundleDisplayName</key><string>OpenDisplay Dev</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.33.2</string>
	<key>CFBundleVersion</key><string>9</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key>
	<array>
		<string>en</string>
		<string>zh-Hans</string>
		<string>ko</string>
		<string>ja</string>
	</array>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
	<key>LSUIElement</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSLocalNetworkUsageDescription</key>
	<string>OpenDisplay connects to your device over the local network in WiFi mode.</string>
	<key>NSBonjourServices</key><array><string>_opensidecar._tcp</string></array>
</dict>
</plist>
PLIST

# Sparkle 自托管更新配置。发布地址与公钥来自本地 .local-signing（不进 git），
# 用环境变量可覆盖，方便验证。只有 --sparkle 时才写入，普通本地构建保持纯净。
if [ "$SPARKLE_ENABLED" = "1" ]; then
  SIGN_DIR="$MACOS_DIR/.local-signing"
  ED_PUB="${OD_SPARKLE_PUBKEY:-$(cat "$SIGN_DIR/ed25519_pub.txt" 2>/dev/null || true)}"
  FEED_URL="${OD_FEED_URL:-https://mengyuefeitian.github.io/opendisplay-harmony/appcast.xml}"
  [ -n "$ED_PUB" ] || { echo "缺少 Ed25519 公钥：$SIGN_DIR/ed25519_pub.txt" >&2; exit 3; }
  /usr/libexec/PlistBuddy -c "Add :SUEnableAutomaticChecks bool true" "$APP/Contents/Info.plist" >/dev/null
  /usr/libexec/PlistBuddy -c "Add :SUFeedURL string $FEED_URL" "$APP/Contents/Info.plist" >/dev/null
  /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $ED_PUB" "$APP/Contents/Info.plist" >/dev/null
  /usr/libexec/PlistBuddy -c "Add :SUDownloadBeforeUpdatePolicy string always" "$APP/Contents/Info.plist" >/dev/null
  echo "    更新源：$FEED_URL"
fi
plutil -lint "$APP/Contents/Info.plist" >/dev/null

# 本地化资源：SwiftUI 的 Text/Button/Section 走 LocalizedStringKey，查的就是
# Contents/Resources/<lang>.lproj/Localizable.strings。这一步不需要 actool，
# 也不需要 Xcode 的 String Catalog 编译 —— .lproj 目录本身就是运行时格式。
# 英文不建 .lproj：key 就是英文原文，找不到条目时自然回退，少一份要维护的空表。
# CFBundleLocalizations / CFBundleDevelopmentRegion 已在上面写死，系统据此按
# 用户首选语言列表逐项匹配，所以「跟随系统语言」是自动的，App 内没有语言开关。
if [ -d "$MACOS_DIR/Mac/Resources" ]; then
  for lproj in "$MACOS_DIR"/Mac/Resources/*.lproj(N); do
    cp -R "$lproj" "$APP/Contents/Resources/"
  done
  echo "    本地化：$(cd "$APP/Contents/Resources" && ls -d *.lproj 2>/dev/null | tr '\n' ' ')"
else
  echo "    本地化：跳过（Mac/Resources 不存在）"
fi

# 图标：上游素材 -> icns（不依赖 actool）。每次构建都按素材重新生成，
# 避免 build/ 里留着一张过期或来源不明的图标。素材缺失就直接失败退出。
"$HERE/make-icon.sh" >/dev/null
cp "$OUT/Icon.icns" "$APP/Contents/Resources/Icon.icns"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string Icon" "$APP/Contents/Info.plist" >/dev/null 2>&1 || \
  /usr/libexec/PlistBuddy -c "Set :CFBundleIconFile Icon" "$APP/Contents/Info.plist" >/dev/null

# 内置 hdc（连同它通过 @rpath 依赖的 libusb_shared.dylib），让下载的 DMG
# 不装 DevEco Studio 也能走 HarmonyOS USB。Hdc.executableURL() 优先查
# Contents/Resources/hdc-tools/hdc。可用 OD_HDC_SRC=/path/to/hdc 覆盖来源。
HDC_SRC="${OD_HDC_SRC:-}"
if [ -z "$HDC_SRC" ]; then
  HDC_CANDIDATES=()
  for root in "${DEVECO_SDK_HOME:-}" "${HOS_SDK_HOME:-}" "${OHOS_SDK_HOME:-}"; do
    [ -n "$root" ] || continue
    HDC_CANDIDATES+=("$root/default/openharmony/toolchains/hdc" "$root/openharmony/toolchains/hdc")
  done
  HDC_CANDIDATES+=(
    "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"
    "$HOME/Library/Huawei/Sdk/openharmony/toolchains/hdc"
  )
  for dir in ${(s/:/)${PATH:-}}; do
    [ -n "$dir" ] && HDC_CANDIDATES+=("$dir/hdc")
  done
  HDC_CANDIDATES+=(/opt/homebrew/bin/hdc /usr/local/bin/hdc)
  for candidate in "${HDC_CANDIDATES[@]}"; do
    if [ -x "$candidate" ]; then HDC_SRC="$candidate"; break; fi
  done
fi
if [ -z "$HDC_SRC" ] || [ ! -x "$HDC_SRC" ]; then
  echo "找不到 hdc。安装 DevEco Studio，或用 OD_HDC_SRC=/path/to/hdc 指定。" >&2
  exit 3
fi
HDC_SRC="${HDC_SRC:A}"
HDC_LIB="$(dirname "$HDC_SRC")/libusb_shared.dylib"
[ -f "$HDC_LIB" ] || { echo "hdc 同目录缺少 libusb_shared.dylib：$(dirname "$HDC_SRC")" >&2; exit 3; }
HDC_BUNDLE="$APP/Contents/Resources/hdc-tools"
mkdir -p "$HDC_BUNDLE"
cp "$HDC_SRC" "$HDC_BUNDLE/hdc"
cp "$HDC_LIB" "$HDC_BUNDLE/libusb_shared.dylib"
chmod 755 "$HDC_BUNDLE/hdc" "$HDC_BUNDLE/libusb_shared.dylib"
echo "    内置 hdc：$HDC_SRC → Contents/Resources/hdc-tools/（$(du -sh "$HDC_BUNDLE" | cut -f1)）"


# 嵌入真实 Sparkle 框架（含 XPC service 与 Updater.app）。必须放在 Contents/Frameworks，
# 且先于签名：Sparkle 在运行时会校验自身 XPC 的签名与宿主一致。
if [ "$SPARKLE_ENABLED" = "1" ]; then
  mkdir -p "$APP/Contents/Frameworks"
  rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
  cp -R "$SPARKLE_FW" "$APP/Contents/Frameworks/Sparkle.framework"
  echo "    已嵌入 Sparkle.framework（$(du -sh "$APP/Contents/Frameworks/Sparkle.framework" | cut -f1)）"
fi

# 本地调试版要能挂调试器：hardened runtime 默认拒绝 task_for_pid，
# 加 get-task-allow 才能 lldb -p。上游 entitlements 是空的，这里基于它再补一个键，
# 保证上游以后加权限（网络客户端之类）时不会被这份拷贝吃掉。
DEV_ENT="$OUT/dev.entitlements"
cp "$MACOS_DIR/Mac/OpenSidecarMac.entitlements" "$DEV_ENT"
/usr/libexec/PlistBuddy -c "Add :com.apple.security.get-task-allow bool true" "$DEV_ENT" >/dev/null 2>&1 || \
  /usr/libexec/PlistBuddy -c "Set :com.apple.security.get-task-allow true" "$DEV_ENT" >/dev/null
# 自签名证书没有 Team ID，hardened runtime 的 library validation 会拒绝加载
# 同样自签的 Sparkle.framework（Team ID 空 vs 空被判为不匹配）。本地自签必须豁免。
# 只加在构建产物上，不写进上游 entitlements。
if [ "$SPARKLE_ENABLED" = "1" ]; then
  /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$DEV_ENT" >/dev/null 2>&1 || \
    /usr/libexec/PlistBuddy -c "Set :com.apple.security.cs.disable-library-validation true" "$DEV_ENT" >/dev/null
fi

echo "==> 4/4 签名"
# 只清主 App 的残留签名。框架的签名由 release 带进来，重签框架内部各层即可，
# 不要删它的 _CodeSignature —— 那会破坏资源封印，导致 invalid resource directory。
rm -rf "$APP/Contents/_CodeSignature"
SIGN_DIR="$MACOS_DIR/.local-signing"
ID_FILE="$SIGN_DIR/id.txt"
KC="$SIGN_DIR/signing.keychain-db"
if [ "$STABLE_ID" = "1" ]; then
  if [ ! -f "$ID_FILE" ] || [ ! -f "$KC" ]; then
    echo "没有本地自签身份，先跑一次：$HERE/setup-local-signing.sh" >&2
    exit 3
  fi
  CERT_SHA1="$(cat "$ID_FILE")"
  security unlock-keychain -p "$(cat "$SIGN_DIR/pass.txt")" "$KC" 2>/dev/null || true
  sign_bundle() { codesign --force --sign "$CERT_SHA1" --keychain "$KC" --options runtime "$@"; }
  echo "    签名身份：本地自签（DR 稳定，屏幕录制授权跨重建保留）"
else
  sign_bundle() { codesign --force --sign - --options runtime "$@"; }
  echo "    签名身份：ad-hoc（每次重建 cdhash 变，屏幕录制需重新授权）"
fi

# Sparkle 框架：一次 --deep 重签覆盖 XPC service 与 Updater.app，
# 让它们和宿主 App 用同一个身份（Sparkle 启动时校验这一点）。
if [ "$SPARKLE_ENABLED" = "1" ]; then
  sign_bundle --deep "$APP/Contents/Frameworks/Sparkle.framework"
fi
# 宿主 App 最后签（会封印整个 Contents，包含已签好的框架）。
sign_bundle --entitlements "$DEV_ENT" "$APP"
codesign -dv "$APP" 2>&1 | grep -E "Identifier|Signature" || true
xattr -cr "$APP" 2>/dev/null || true

echo
echo "产物：$APP"
echo "日志：~/Library/Logs/OpenDisplay Dev/opendisplay.log"
echo "屏幕录制：系统设置 → 隐私与安全性 → 屏幕录制 勾选「OpenDisplay Dev」，然后重启 App。"
if [ "$STABLE_ID" = "0" ]; then
  echo "  ⚠️ ad-hoc 签名下每次重建都要重新勾。想只勾一次就用 --stable-id（先跑 setup-local-signing.sh）。"
fi

if [ "$OPEN_AFTER" = "1" ]; then
  pkill -f "OpenDisplay Dev.app/Contents/MacOS/OpenDisplay" 2>/dev/null || true
  open "$APP"
fi
