# no-xcode：不装 Xcode 的本地开发脚手架

只对这份 clone 生效。已加进 `macos/.git/info/exclude`，**不会进分支、不会进 PR**。
上游发布版由维护者用 Developer ID 签名，与这里无关。

## 四个命令

```bash
# 构建 + ad-hoc 签名 + 启动
macos/tools/no-xcode/build.sh --open

# 构建 + 本地自签（屏幕录制授权只勾一次，重建不再失效）
macos/tools/no-xcode/setup-local-signing.sh   # 只需跑一次
macos/tools/no-xcode/build.sh --stable-id --open

# 跑上游全部单测（无 XCTest，246 个）
macos/tools/no-xcode/run-tests.sh
macos/tools/no-xcode/run-tests.sh VideoEncoder   # 过滤

# 生成 App 图标（iconutil，不用 actool）
macos/tools/no-xcode/make-icon.sh

# 打 DMG（dmgbuild 直接写 .DS_Store，不要 Finder 自动化权限）
macos/tools/no-xcode/package-dmg.sh --build --stable-id
```

## 文件

| 文件 | 作用 |
|---|---|
| `env.sh` | 探测可用的 SDK / target。**不能看退出码**：swift 报 40 个 error 仍返回 0，要抓输出里的 `error:` |
| `build.sh` | 编译 → 组 bundle → 图标 → 内置 hdc（`Contents/Resources/hdc-tools/`，连 `libusb_shared.dylib`，可用 `OD_HDC_SRC` 指定）→ 签名。产物 `macos/build/OpenDisplay Dev.app` |
| `SparkleStub.swift` | Sparkle 的存根模块（上游用 SPM 拉 Sparkle，本地没法跑 SPM 解析） |
| `XCTestShim.swift` | 模块名就叫 `XCTest`，顶替 SDK 里不存在的 `XCTest.framework` |
| `gen-tests.py` | 静态扫 `MacTests/*.swift` 生成测试清单（没有反射可用） |
| `TestRunner.swift` | 测试运行器，按 XCTest 的 setUp/tearDown 顺序跑 |
| `run-tests.sh` | 上面三件串起来，带 `-D DEBUG -enable-testing` |
| `make-icon.sh` | **只读上游素材**：把 `Mac/Assets.xcassets/AppIcon{,-Dev}.appiconset` 的 PNG 拷成 10 个槽位 → `iconutil` 打包 `.icns`。默认 `AppIcon-Dev`（灰度，对应 Debug），`--release` 用彩色 `AppIcon`。素材缺失直接失败，**不自行绘制** |
| `setup-local-signing.sh` | 在 `macos/.local-signing/` 造独立钥匙串 + 自签证书 |
| `package-dmg.sh` | 打包 DMG：检验版本/架构 → 保险旧挂载点 → dmgbuild → `hdiutil verify` → 打印 sha256 |
| `dmg-settings.py` | dmgbuild 的窗口布局：640×380、图标 104、两个落点 (160,182)/(480,182) |
| `make-dmg-background.swift` | 现画 DMG 背景图（640×380 / 72 dpi，和图标坐标同一套坐标算出来） |

## 调试

```bash
lldb -b -p $(pgrep -f "OpenDisplay Dev.app/Contents/MacOS/OpenDisplay") \
     -o "thread list" -o detach -o quit
sample <pid> 2      # Time Profiler 式快照
heap <pid>          # 内存分布
leaks <pid>         # 泄漏
```

`build.sh` 会给本地构建加 `com.apple.security.get-task-allow`，否则 hardened runtime 拒绝 attach，
报 `Not allowed to attach to process`。

## 已踩的坑

1. `MacOSX27.0.sdk` / `MacOSX.sdk` 在本机是坏的 —— `import SwiftUI` 解析不出 `App`/`Scene`。只有 26.5 / 26 能用。
2. swift 在报错时退出码仍为 0，所以 SDK 探测必须看输出内容。
3. zsh 不对未加引号的变量分词，`for x in $list` 只会拿到一整个字符串。
4. XCTest stub 必须**同时**产出 `.swiftmodule` 和 `libXCTest.a`，否则运行期 flat namespace 找不到符号。
5. 被测源码要带 `-D DEBUG`，否则 `VideoEncoder` 的 `sessionForTesting` 等测试钩子不存在。
6. `MacReceiver/` 里有自己的 `AppDelegate`，整目录编进来会和主 App 冲突 —— 只取 `FullscreenPreference.swift`。
7. OpenSSL 3 的 PKCS12 要 `-legacy` 才能被 `security import` 认。
8. 自签证书不受信任，`find-identity -p codesigning` 显示 0 个；用证书 SHA-1 当 `--sign` 值 + `--keychain` 即可，不要动用户钥匙串搜索列表。
9. Finder 自动化在这台机器上直接 `-10004`（`osascript` 取启动盘名都失败），所以 DMG 布局不能走 AppleScript，用 dmgbuild。
10. zsh 的 glob 没匹配会**直接报错中断**（`no matches found`）；清理挂载点要用 `(N)` 修饰符：`/Volumes/OpenDisplay Dev*(N)`。
11. dmgbuild 2.x 已忽略 `compression_level`，设了只会打一条 FutureWarning。
12. 背景图必须按 1:1 像素出（640×380 @72dpi）。用 `lockFocus` 在 Retina 屏上会悄悄出 2x 图，Finder 放大一倍后和图标坐标错位。
13. `NSGraphicsContext.setShadow(_:)` 不存在；加阴影用 `NSShadow.set()` 并靠 `save/restoreGraphicsState` 恢复。
14. `hdc fport rm` 只给本地端口删不掉规则（报 `ruler is not exist` 且退出码 0）；必须 `fport rm tcp:<local> tcp:<remote>`。
