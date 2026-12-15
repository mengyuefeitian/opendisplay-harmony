# 更新日志

每个发布版本的完整变更，含提交引用。**Release 页面只放总结**，过程细节记在这里：
改到一半又修回来的反复、试错路径、为什么这么改，都留在这一层，不往发布说明里堆。

发布命名：`MacOS-V1.32.6` / `Harmony-V1.2.0`，标题只写版本号。历史 tag
（`macos-1.32.6`、`v1.2.0`）不改名 —— tag 是下载 URL 的一部分。

---

## macOS 发送端

### 1.33.2 — 2026-12-15

**内置 hdc，DMG 开箱支持 HarmonyOS USB**

- `build.sh` 组装 bundle 时，把 hdc 及它经 `@rpath` 依赖的 `libusb_shared.dylib`
  拷进 `Contents/Resources/hdc-tools/`；搜索顺序同运行时的 SDK 环境变量 → DevEco
  Studio → `~/Library/Huawei/Sdk` → PATH → Homebrew，可用 `OD_HDC_SRC` 覆盖，
  找不到直接构建失败
- `Hdc.executableURL()` 新增内置候选并排在最前（要求可执行位），外部查找作为回退，
  因此本机没装 DevEco Studio 也能走 USB；没有内置副本的旧构建行为不变
- 保留 hdc / libusb 原有的 Huawei Developer ID 签名，主 App 仍用本地自签；
  `codesign --verify --deep --strict` 通过，实测内置 hdc 3.2.0f 可列出已连设备
- `HdcTests` 新增 3 条：内置优先于其他位置、内置缺失回退 SDK、内置文件无执行位时忽略

### 1.33.1 — 2026-12-12 · `MacOS-V1.33.1`

**同步上游 v1.33.0**

- 移植 Portal：把发送端的鼠标键盘经**直连线缆**借给另一台 Mac 的桌面，新增
  `PortalCapture` / `PortalSender` / `PortalWire` / `PortalEdge`、接收端
  `PortalInjector` / `PortalVisit`、`BackgroundCursor`，以及四组单测（对应上游 `f907a3f`）
- 接收端菜单栏在共享指针进入时随指针滑出的修复（对应上游 `028979b`）
- `Shared/Protocol.swift` 新增 `portal` / `portalMove` / `portalKey` 等 10 条消息，
  `PROTOCOL.md` 新增 6.8 节；同步 `StreamReceiver`、`project.yml` 与 OpenDisplay 图标资源

**本地适配（未照搬上游）**

- 菜单栏仍走自管 `NSStatusItem` + `NSPanel`：上游把 `MenuBarExtra` 的 `Image` 换成
  自有图标资源，我们这一侧早已不用 `MenuBarExtra`，冲突取我方
- 辅助功能帮助文案跟随上游新语义（键鼠共享也需要该权限），补 ja / ko / zh-Hans 翻译
- `run-tests.sh` 把 `MacReceiver/PortalVisit.swift` 纳入测试编译 —— 它是纯状态机，
  只依赖 `PortalWire`，这样上游 4 组测试全跑，不必裁剪

**兼容性**

- 上游 Portal 只在会话满足 link-local 直连（`169.254.x` / `fe80::`）时才安装 event tap；
  hdc 走 loopback 转发时既不满足 `DirectCable.carries`，鸿蒙端也不发 `portal` offer，
  因此对鸿蒙链路零影响
- 版本号 1.33.1 = 上游 1.33.0 的功能 + 本仓库的鸿蒙支持

### 1.32.6 — 2026-12-11 · `MacOS-V1.32.6`（tag `macos-1.32.6`）

**修复**

- 更新弹窗与「正在检查更新」窗口被菜单栏面板永久压住，用户点不到（`47fe470`）
- 更新源 `<sparkle:version>` 填的是营销版本号，Sparkle 拿它与本机 `CFBundleVersion`
  比较时误判"本机更新"，于是明明有新版本却提示"已是最新"（`e94a76c`）

**改进**

- 菜单栏面板改为自管 `NSStatusItem` + `NSPanel`，不再依赖 `MenuBarExtra(isInserted:)`
  的内部状态；「App 显示于」在程序坞与菜单栏之间切换后图标仍可用（`47fe470`）
- 菜单栏模式不再出现 Dock 图标，也不再产生第二个内容相同的窗口（`47fe470`）

**发布机制**

- macOS 每个版本独立 Release，不再附在鸿蒙版本节点下（`68be447`）
- 版本占用门禁改为扫描全部 Release 的资产，换 tag 上传同名包不再能绕过（`68be447`）
- README 与首页的版本号由 workflow 从 Releases 自动同步（`a34b39e`）

### 1.32.5 — 2026-12-11 ·（无独立 release，附件已从 `Harmony-V1.2.0` 移除）

与 1.32.6 代码相同，是自动更新链路打通后的第一个带 Sparkle 完整实现的打包版本
（`532f47e`）。发布后才发现它测不了自己的更新 —— 见 1.32.6。DMG 仅本地保留，
不再对外分发。

### 1.32.3 — 2026-12-11 · 附于 `Harmony-V1.2.0`

**新增**

- 自托管 Sparkle 2.10.1 自动更新：EdDSA 文件密钥（不碰钥匙串）、四语 appcast、
  由 GitHub Pages 提供 feed（`b77b87f`）

**构建**

- 复用本地自签身份；因无 Team ID 需开 `com.apple.security.cs.disable-library-validation`
- 版本号占用门禁 `assert-version-fresh.sh`（`9424e3e`）
- macOS 源码纳入主线仓库（`fc5c5a0`）

**发布**

- DMG 从 `v1.0.0` 迁至 `v1.2.0`（`000e669`）

### 1.32.2 — 2026-12-11 · 附于 `Harmony-V1.0.0`

**修复**

- 锁屏 → 唤醒手机端 → 解锁后画面冻结数分钟：ScreenCaptureKit 流存活但停止投帧，
  `capFps` 长期为 0；控制台从不可捕获恢复为可捕获时自动重建捕获（`ConsoleCaptureWatch`，
  随基线 `fc5c5a0` 进入主线）

---

## HarmonyOS 接收端

### 1.2.1 — 2026-12-15 · `Harmony-V1.2.1`（versionCode 100141）

**新增**

- 「设置与帮助 → USB 连接」改为全屏说明页：写明 USB 模式需先开启开发者模式与
  USB 调试，列出三步开启方法；返回后无需重启应用（`ae68dd6`）
- 说明页单按钮按开发者模式状态自动路由：未开启 → 关于本机（连点软件版本 7 次），
  已开启 → 开发者选项；拉起失败退回关于本机（`ae68dd6`）

**修复**

- 串流时打开设置/帮助等子页，状态栏被隐藏、标题顶进系统栏区域；现在只有首页
  串流才沉浸，子页恢复状态栏与顶部避让（`ae68dd6`）
- 浅色子页的状态栏/导航栏底色跟随页面底色，不再出现顶部黑条；状态栏图标随
  页面明暗切换（`ae68dd6`）
- 转屏后顶部避让高度不更新（`ae68dd6`）

### 1.2.0 — 2026-12-11 · `Harmony-V1.2.0`（versionCode 100120）

**新增**

- 首次启动隐私同意闸门：未同意前不广播 mDNS、不监听端口（不是只盖遮罩）（`47d85db`）
- 隐私政策与用户协议内置于应用，中英各一份，日韩界面回落英文（`47d85db`）

**变更**

- 包名 `com.opendisplay.harmonypoc` → `com.OpenDisplay.xiaoan`：旧版不会自动升级，
  需先卸载；设备名等偏好不继承（`97b8dd8`）
- 关于页重新分组，新增邮箱与客服微信、两份法务文本入口（`97b8dd8`）
- `INTERNET` / `GET_NETWORK_INFO` 补权限用途说明（`97b8dd8`）

### 1.0.0 — 2026-12-10 · `Harmony-V1.0.0`（versionCode 100100）

**新增**

- 四语界面（中 / 英 / 日 / 韩），跟随系统，未匹配回落英文（`0e948fe`）
- 广播跟随网络变化：Wi-Fi 重开后自动重新注册，不再留下无法移除的实例（`c53fdc2`）
- 广播名去掉 `OpenDisplay-` 前缀，与上游 iOS / Android 一致（`ec9481f`）
- 身份跨传输一致：同一 installId 同时写进 Bonjour TXT 与 `hello.id`（`ec9481f`）

**修复**

- 手机横屏时界面挤在左侧窄条（导航栏固定 Stack 模式）
- 版本号改为从应用包读取，不再写死

**升级注意**：versionCode 由 `1000000` 变为 `100100`，系统判定为降级，从 0.1.0
升级必须先卸载旧版。

### 0.1.0 — 2026-12-10 · `Harmony-V0.1.0`

首个可试用版本：Wi-Fi 收流（`_opensidecar._tcp`）、pv3 协议、HEVC 硬解、
输入回传、设置页诊断面板。
