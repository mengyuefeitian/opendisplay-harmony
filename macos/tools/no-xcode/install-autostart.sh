#!/bin/zsh
# 让 OpenDisplay Dev 在登录后自动启动（无屏 Mac mini 场景）。
#
#   install-autostart.sh              # 安装：登录即启动，崩溃自动拉起
#   install-autostart.sh --uninstall  # 移除
#   install-autostart.sh --status     # 看当前状态
#
# 为什么用 LaunchAgent 而不是 SMAppService：SMAppService 注册后 macOS 13+
# 会把开关放进「系统设置 → 通用 → 登录项」，而 headless 的机器（没有主屏幕）
# 没人能去点那次确认。LaunchAgent 由 launchd 直接接管，写文件即生效。
#
# App 路径按顺序找：/Applications 优先（DMG 装出来的稳定位置），
# 找不到才用 macos/build 下的构建产物。
set -euo pipefail

HERE="${0:A:h}"
MACOS_DIR="${HERE:h:h}"
LABEL="com.peetzweg.opensidecar.mac.debug.autostart"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

find_app() {
  local candidates=(
    "/Applications/OpenDisplay Dev.app"
    "$MACOS_DIR/build/OpenDisplay Dev.app"
  )
  for app in $candidates; do
    [ -x "$app/Contents/MacOS/OpenDisplay" ] && { print -r -- "$app"; return 0; }
  done
  return 1
}

case "${1:-install}" in
  --status)
    if launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
      echo "已安装：$LABEL"
      launchctl print "gui/$UID/$LABEL" | grep -E "state|program|path =" | head -5
    else
      echo "未安装"
    fi
    exit 0
    ;;
  --uninstall)
    if launchctl print "gui/$UID/$LABEL" >/dev/null 2>&1; then
      launchctl bootout "gui/$UID/$LABEL" || true
      echo "已停止并移除 $LABEL"
    else
      echo "本来就没装"
    fi
    rm -f "$PLIST"
    exit 0
    ;;
  install|"") ;;
  *) echo "未知参数：$1（只接受 --uninstall / --status）" >&2; exit 2 ;;
esac

APP="$(find_app)" || {
  echo "找不到 OpenDisplay Dev.app（先装 DMG 到 /Applications，或先构建一次）" >&2
  exit 1
}
BIN="$APP/Contents/MacOS/OpenDisplay"

echo "==> App：$APP"
mkdir -p "$HOME/Library/LaunchAgents"

cat > "$PLIST" <<PLIST_END
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <!-- 正常退出（用户点 Quit）不再拉起，崩溃才自动重启。 -->
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ThrottleInterval</key>
  <integer>10</integer>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardOutPath</key>
  <string>/tmp/opendisplay-autostart.out</string>
  <key>StandardErrorPath</key>
  <string>/tmp/opendisplay-autostart.err</string>
</dict>
</plist>
PLIST_END

plutil -lint "$PLIST" >/dev/null
echo "==> 写入 $PLIST"

# 已经在跑就先卸载旧定义，再加载新文件（幂等）。
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true

# 从会话外（ssh、自动化、非 Aqua 上下文）调用时拿不到 launchd 的 bootstrap
# 授权，会返回 Error 5: Input/output error，且系统日志里一条记录都没有 ——
# 那说明请求在 mach 层就被拒了，与 plist 内容无关。这种情况必须由用户在
# 自己的「终端」里跑一次，所以这里不裸退，而是把可执行的下一步打出来。
if ! launchctl bootstrap "gui/$UID" "$PLIST" 2>/dev/null; then
  echo
  echo "注册失败：launchd 拒绝（通常是当前会话没有 bootstrap 授权）。"
  echo "plist 已经写好且校验通过：$PLIST"
  echo "请在「终端」App 里执行一次："
  echo "  launchctl bootstrap gui/$UID \"$PLIST\""
  exit 1
fi

launchctl enable "gui/$UID/$LABEL"

echo
echo "完成。下次登录会自动启动；现在就先起一份："
launchctl kickstart "gui/$UID/$LABEL" 2>/dev/null && echo "已启动" || echo "（kickstart 失败，手动 open 一次即可）"
echo
echo "查看状态：$0 --status"
echo "撤销：      $0 --uninstall"
