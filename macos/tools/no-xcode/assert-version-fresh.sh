#!/bin/zsh
# 版本号占用门禁：同一版本号只允许产出一份安装包，禁止覆盖。
#
#   zsh assert-version-fresh.sh [version]
#
# 检查三处占用：
#   1. 本地 DMG 产物  macos/build/dmg/OpenDisplay-Dev-<version>-*.dmg
#   2. 更新源          docs/appcast.xml 是否已含该版本
#   3. GitHub Release  任一条 release 的资产是否已含该版本
#
# 任一处占用即 exit 1，并打印建议的下一个第三位版本号。
# 不传版本参数时，从 build.sh 的 CFBundleShortVersionString 读取。
#
# macOS 每个版本发自己独立的 release（tag 形如 macos-1.32.6），同时历史上
# 也有把 DMG 附在 v1.2.0 下的包，所以远程检查扫描**所有** release 的资产，
# 不再只认一个固定 tag —— 否则换个 tag 上传同名 DMG 就能绕过门禁。
#
# 环境变量：
#   OD_SKIP_REMOTE=1   跳过 GitHub Release 检查（离线 / 单测用）
#   OD_SKIP_FEED=1     跳过 appcast 检查
#   OD_REPO            要检查的仓库（默认 mengyuefeitian/opendisplay-harmony）
set -uo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
ROOT="${MACOS_DIR:h}"
DMG_DIR="$MACOS_DIR/build/dmg"
BUILD_SH="$HERE/build.sh"
APPCAST="$ROOT/docs/appcast.xml"
RELEASE_TAG="${OD_RELEASE_TAG:-v1.2.0}"
REPO="${OD_REPO:-mengyuefeitian/opendisplay-harmony}"
SKIP_REMOTE="${OD_SKIP_REMOTE:-0}"
SKIP_FEED="${OD_SKIP_FEED:-0}"

if [ "$#" -ge 1 ] && [ -n "$1" ]; then
  VERSION="$1"
else
  VERSION="$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\([^<]*\)<\/string>.*/\1/p' "$BUILD_SH" | head -1)"
fi
[ -n "$VERSION" ] || { echo "无法读取版本号（参数或 build.sh 都为空）" >&2; exit 2; }

# 建议的下一个版本：第三位 +1；第二/第一位不动（要升大版本请先咨询）。
NEXT="$(printf '%s\n' "$VERSION" | awk -F. 'NF>=3{printf "%s.%s.%d", $1, $2, $3+1; next}{print $0".1"}')"

OCCUPIED=0
REASONS=()

# 1) 本地 DMG 产物（zsh (N) 修饰符：无匹配时展开为空）
for f in "$DMG_DIR"/OpenDisplay-Dev-"$VERSION"-*.dmg(N); do
  [ -e "$f" ] || continue
  OCCUPIED=1
  REASONS+=("本地产物：$f")
done

# 2) 更新源 appcast
if [ "$SKIP_FEED" != "1" ] && [ -f "$APPCAST" ]; then
  if grep -q "OpenDisplay-Dev-$VERSION-" "$APPCAST" 2>/dev/null || \
     grep -q "<sparkle:version>$VERSION</sparkle:version>" "$APPCAST" 2>/dev/null; then
    OCCUPIED=1
    REASONS+=("更新源 appcast.xml 已发布 $VERSION")
  fi
fi

# 3) GitHub Release（gh 可用且未跳过远程检查时）—— 扫描所有 release 的资产
if [ "$SKIP_REMOTE" != "1" ] && command -v gh >/dev/null 2>&1; then
  REMOTE="$(gh api "repos/$REPO/releases?per_page=100" --paginate \
              --jq '.[].assets[].name' 2>/dev/null || true)"
  if [ -n "$REMOTE" ]; then
    if printf '%s\n' "$REMOTE" | grep -q "^OpenDisplay-Dev-$VERSION-"; then
      OCCUPIED=1
      REASONS+=("GitHub Release 已含版本 $VERSION（扫描了全部 release 的资产）")
    fi
  else
    echo "警告：无法查询 GitHub Release（gh 未登录或网络不通），远程占用检查已跳过" >&2
  fi
fi

if [ "$OCCUPIED" = "1" ]; then
  echo "✗ 版本 $VERSION 已被占用，禁止打包。" >&2
  echo "  一个版本号只能对应一份安装包，否则无法回溯是哪个构建。" >&2
  for r in "${REASONS[@]}"; do echo "    - $r" >&2; done
  echo "  请先提升 build.sh 的 CFBundleShortVersionString 与 CFBundleVersion，再打包。" >&2
  echo "  建议：$VERSION -> $NEXT（第三位 +1；如需提升第二/第一位请先咨询）。" >&2
  exit 1
fi

echo "✓ 版本 $VERSION 未被占用，可以打包（已检查：本地 DMG / appcast / GitHub Release）。"
exit 0
