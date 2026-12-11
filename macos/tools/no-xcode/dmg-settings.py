# dmgbuild 设置：OpenDisplay 本地开发版
#
# 由 package-dmg.sh 调用，参数通过 -D 注入：
#   -D app=<.app 绝对路径>
#   -D background=<背景图绝对路径>
#   -D icon=<.icns 绝对路径>
#
# 这里不碰 Finder 自动化：dmgbuild 直接写 .DS_Store，所以不需要
# 「系统设置 → 隐私与安全性 → 自动化」授权，任何机器/CI 上的结果都一样。

import os.path

app_path = defines["app"]
bg_path = defines.get("background")
icns_path = defines.get("icon")
app_name = os.path.basename(app_path)

volume_name = defines.get("volume_name", "OpenDisplay Dev")
format = "UDZO"
filesystem = "HFS+"
# dmgbuild 2.x 已忽略 compression_level（UDZO 自带 zlib 压缩），不再设置

files = [app_path]
symlinks = {"Applications": "/Applications"}

if icns_path and os.path.exists(icns_path):
    icon = icns_path

if bg_path and os.path.exists(bg_path):
    background = bg_path

# 窗口与背景图同尺寸（640×420），图标落点和背景里的两个空位严格对齐
window_rect = ((140, 170), (640, 380))
default_view = "icon-view"
icon_size = 104
text_size = 13

show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_locations = {
    app_name: (160, 182),
    "Applications": (480, 182),
}
