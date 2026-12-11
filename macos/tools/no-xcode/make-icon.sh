#!/bin/zsh
# 本地开发专用：把上游素材目录里的 AppIcon 打成 macos/build/Icon.icns。
#
# 这里【不画图】。图标是上游设计资源，唯一来源是：
#   macos/Mac/Assets.xcassets/AppIcon.appiconset        （彩色，正式版）
#   macos/Mac/Assets.xcassets/AppIcon-Dev.appiconset    （灰度反色，Debug 版）
# 选择规则照抄上游 project.yml：ASSETCATALOG_COMPILER_APPICON_NAME 在 Debug
# 配置下被覆盖为 AppIcon-Dev，其余为 AppIcon。
#
# 用法：
#   make-icon.sh            # dev 构建，用 AppIcon-Dev（默认）
#   make-icon.sh --release  # 正式构建，用 AppIcon
#
# 素材缺失时直接失败退出，不做任何替代生成。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
OUT="$MACOS_DIR/build"
ASSETS="$MACOS_DIR/Mac/Assets.xcassets"

VARIANT="AppIcon-Dev"
for arg in "$@"; do
  case "$arg" in
    --release) VARIANT="AppIcon" ;;
    --dev)     VARIANT="AppIcon-Dev" ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg（只接受 --dev / --release）" >&2; exit 2 ;;
  esac
done

SET="$ASSETS/$VARIANT.appiconset"
[ -d "$SET" ] || { echo "官方图标集不存在：$SET" >&2; exit 1; }
[ -f "$SET/Contents.json" ] || { echo "官方图标集缺少 Contents.json：$SET" >&2; exit 1; }

# icns 槽位 -> appiconset 里的源文件（与 Contents.json 的映射一致）
typeset -a SLOTS SOURCES
SLOTS=(icon_16x16.png icon_16x16@2x.png icon_32x32.png icon_32x32@2x.png \
       icon_128x128.png icon_128x128@2x.png icon_256x256.png icon_256x256@2x.png \
       icon_512x512.png icon_512x512@2x.png)
SOURCES=(icon_16.png icon_32.png icon_32.png icon_64.png \
         icon_128.png icon_256.png icon_256.png icon_512.png \
         icon_512.png icon_1024.png)

missing=0
for src in $SOURCES; do
  [ -f "$SET/$src" ] || { echo "缺少图标素材：$SET/$src" >&2; missing=1; }
done
[ "$missing" -eq 0 ] || { echo "官方素材不完整，停止（不会自行生成替代图标）" >&2; exit 1; }

# 上游 1024 图必须是 1024×1024，否则说明素材被换过
W="$(sips -g pixelWidth "$SET/icon_1024.png" | awk '/pixelWidth/{print $2}')"
[ "$W" = "1024" ] || { echo "icon_1024.png 尺寸异常：${W}px" >&2; exit 1; }

mkdir -p "$OUT"
ICONSET="$OUT/Icon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

echo "==> 图标变体：$VARIANT（来源 $SET）"
for i in {1..10}; do
  cp "$SET/${SOURCES[$i]}" "$ICONSET/${SLOTS[$i]}"
done

iconutil -c icns "$ICONSET" -o "$OUT/Icon.icns"
rm -rf "$ICONSET"
ls -lh "$OUT/Icon.icns"
echo "完成。build.sh 会把它放进 app bundle（CFBundleIconFile=Icon）。"
