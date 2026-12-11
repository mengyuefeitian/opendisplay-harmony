#!/bin/zsh
# 打 DMG 安装包（不装 Xcode、不碰 Finder 自动化）。
#
#   macos/tools/no-xcode/package-dmg.sh                 # 用现有构建产物打包
#   macos/tools/no-xcode/package-dmg.sh --build         # 先重建再打包
#   macos/tools/no-xcode/package-dmg.sh --build --stable-id
#   macos/tools/no-xcode/package-dmg.sh --open          # 打完自动挂载查看
#   macos/tools/no-xcode/package-dmg.sh --force         # 覆盖同版本旧包
#
# 产物：macos/build/dmg/OpenDisplay-Dev-<version>-arm64.dmg
#
# 为什么不用 create-dmg / AppleScript：那两条路都要「系统设置 → 隐私与安全性
# → 自动化」里给 Finder 授权（headless 环境和沙箱进程根本拿不到，osascript 只
# 会回一个 -10004）。这里用 dmgbuild 直接写 .DS_Store，布局是确定性的，
# 也不再依赖哪台机器打包。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
OUT="$MACOS_DIR/build"
APP="$OUT/OpenDisplay Dev.app"
DMG_DIR="$OUT/dmg"
BG="$OUT/dmg-background.png"
VENV="$HERE/.venv"
VOLNAME="OpenDisplay Dev"

DO_BUILD=0
STABLE_ID=0
SPARKLE=0
OPEN_AFTER=0
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --build) DO_BUILD=1 ;;
    --stable-id) STABLE_ID=1 ;;
    --sparkle) SPARKLE=1 ;;
    --open) OPEN_AFTER=1 ;;
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

# ---- 1/5 构建（可选）
if [ "$DO_BUILD" = "1" ]; then
  BUILD_ARGS=()
  [ "$STABLE_ID" = "1" ] && BUILD_ARGS+=(--stable-id)
  [ "$SPARKLE" = "1" ] && BUILD_ARGS+=(--sparkle)
  "$HERE/build.sh" "${BUILD_ARGS[@]}"
elif [ ! -d "$APP" ]; then
  echo "没有构建产物：$APP" >&2
  echo "先跑 $HERE/build.sh，或加 --build 让我先构建。" >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
ARCH="$(lipo -archs "$APP/Contents/MacOS/OpenDisplay" 2>/dev/null | awk '{print $1}')"
[ -n "$ARCH" ] || ARCH="arm64"
mkdir -p "$DMG_DIR"
DMG="$DMG_DIR/OpenDisplay-Dev-$VERSION-$ARCH.dmg"

if [ -e "$DMG" ] && [ "$FORCE" = "0" ]; then
  echo "同版本 DMG 已存在：$DMG" >&2
  echo "要么加 --force 覆盖，要么先把 build/OpenDisplay 的 CFBundleShortVersionString 往上加。" >&2
  echo "（沿用上游规矩：一个版本号只对应一份安装包，出问题才追得到是哪个构建。）" >&2
  exit 1
fi

# 参考脚本没有把版本写进 app 之外的任何地方，这里也一样：DMG 名里的版本号
# 必须和 bundle 内的完全一致，否则用户装了之后对不上号。
echo "==> 打包 OpenDisplay Dev $VERSION ($ARCH)"

# ---- 2/5 dmgbuild（私有 venv，不进仓库）
if [ ! -x "$VENV/bin/dmgbuild" ]; then
  echo "==> 2/5 初始化 dmgbuild（只在本机 tools/no-xcode/.venv，不进仓库）"
  [ -d "$VENV" ] || python3 -m venv "$VENV"
  "$VENV/bin/python" -m pip -q install --upgrade pip >/dev/null 2>&1 || true
  "$VENV/bin/python" -m pip -q install dmgbuild >/dev/null
fi
[ -x "$VENV/bin/dmgbuild" ] || { echo "dmgbuild 安装失败" >&2; exit 1; }

# ---- 3/5 背景图（缓存；--force 时重画）
if [ "$FORCE" = "1" ] || [ ! -f "$BG" ]; then
  echo "==> 3/5 生成窗口背景图"
  BGEN="$OUT/make-dmg-background"
  source "$HERE/env.sh"
  SDK="$(od_resolve_sdk)" || { echo "没有可用 SDK" >&2; exit 2; }
  TARGET="$(od_resolve_target)"
  swiftc -o "$BGEN" -swift-version 5 -sdk "$SDK" -target "$TARGET" \
    "$HERE/make-dmg-background.swift" 2>&1 | grep -Ev 'target-arch-variant' || true
  [ -x "$BGEN" ] || { echo "背景图渲染器编译失败" >&2; exit 1; }
  "$BGEN" "$BG" "OpenDisplay Dev"
else
  echo "==> 3/5 复用背景图 $(basename "$BG")"
fi

# 上一次异常退出可能留下挂载点，先清掉，否则 dmgbuild 会以「卷名已被占用」失败
# （zsh 的 (N) 修饰符：没有匹配时展开为空，而不是直接报 no matches found）
for vol in /Volumes/"$VOLNAME"*(N); do
  if [ -d "$vol" ]; then
    hdiutil detach "$vol" >/dev/null 2>&1 || true
  fi
done

# ---- 4/5 生成 DMG
echo "==> 4/5 生成磁盘映像"
rm -f "$DMG"
"$VENV/bin/dmgbuild" \
  -s "$HERE/dmg-settings.py" \
  -D "app=$APP" \
  -D "background=$BG" \
  -D "icon=$OUT/Icon.icns" \
  -D "volume_name=$VOLNAME" \
  "$VOLNAME" "$DMG"

# ---- 5/5 校验
echo "==> 5/5 校验"
hdiutil verify "$DMG" >/dev/null
SIZE="$(du -h "$DMG" | awk '{print $1}')"
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"
echo
echo "产物：$DMG"
echo "大小：$SIZE    arch=$ARCH"
echo "sha256：$SHA"
echo
echo "本地开发版：首次启动需在 系统设置 → 隐私与安全性 → 屏幕录制 勾选「OpenDisplay Dev」。"
echo "正式发布必须由上游维护者用 Developer ID 签名并公证；这个包只是本机自用/联调。"

if [ "$OPEN_AFTER" = "1" ]; then
  open "$DMG"
fi
