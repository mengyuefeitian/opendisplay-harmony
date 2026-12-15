<div align="center">

<img src="harmony/AppScope/resources/base/media/app_icon.png" width="88" alt="OpenDisplay HarmonyOS 接收端" />

# OpenDisplay HarmonyOS Receiver

**把鸿蒙手机 / 平板变成 Mac 的第二块扩展屏 —— 遵循 OpenDisplay pv3 协议，Wi-Fi 下 Mac 端无需改动。**

[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg?style=for-the-badge)](LICENSE)
[![Protocol](https://img.shields.io/badge/protocol-pv3-2ea44f?style=for-the-badge)](https://github.com/peetzweg/opendisplay/blob/main/PROTOCOL.md)
[![Platform](https://img.shields.io/badge/HarmonyOS-API%2026%2B-0A59F7?style=for-the-badge)](#环境要求)

<!-- versions:start -->
<a href="https://github.com/mengyuefeitian/opendisplay-harmony/releases/download/MacOS-V1.33.1/OpenDisplay-Dev-1.33.1-arm64.dmg"><img alt="macOS Dev v1.33.1" src="https://img.shields.io/badge/macOS_Dev-v1.33.1-2ea44f?style=for-the-badge&logo=apple&logoColor=white"></a>
<a href="https://github.com/mengyuefeitian/opendisplay-harmony/releases/download/v1.2.1/OpenDisplay-1.2.1-100141-unsigned.hap"><img alt="HarmonyOS HAP v1.2.1" src="https://img.shields.io/badge/HarmonyOS_HAP-v1.2.1-0A59F7?style=for-the-badge"></a>
<!-- versions:end -->

<sub>点徽章直接下载对应安装包 · 全部版本见 <a href="https://github.com/mengyuefeitian/opendisplay-harmony/releases">Releases</a> · 逐版明细见 <a href="docs/changelog.md">更新日志</a></sub>

[这是什么](#这是什么) · [功能](#功能) · [工作原理](#工作原理) · [快速开始](#快速开始) · [构建与测试](#构建与测试) · [已知限制](#当前状态与已知限制) · [与上游的关系](#与上游的关系) · [许可](#许可)

</div>

> **非官方项目**：本仓库是独立维护的第三方接收端实现，与 [peetzweg/opendisplay](https://github.com/peetzweg/opendisplay) 作者无关联，也未获其背书。使用问题请提到本仓库 Issues，不要报到上游。

---

## 这是什么

[OpenDisplay](https://github.com/peetzweg/opendisplay) 是一个 GPL-3.0 的开源扩展屏方案：Mac（或 Linux）把桌面编码成 H.264 / HEVC 视频流，通过一条 TCP 连接送给接收端，接收端解码显示，并把触摸回传成 Mac 上的点击与滚动。官方提供了 iOS / iPadOS、Android、macOS、Linux 的接收端，鸿蒙设备不在支持列表里。

本项目补上这块：一个用 **ArkTS + HarmonyOS NDK** 写的 HarmonyOS 接收端，实现上游 [PROTOCOL.md](https://github.com/peetzweg/opendisplay/blob/main/PROTOCOL.md) 的 **pv3**（协议版本 3）。在 Wi-Fi 模式下，Mac 上的 OpenDisplay 发送端**不用改一行代码**——鸿蒙设备像 iPhone 一样通过 Bonjour 被发现，被识别为一台可扩展显示器。

已用真实的 `OpenDisplay.app`（v1.31.0）在真机上完成端到端联调：HEVC 1024×2288@60fps、解码错误 0、XComponent 显示真实 Mac 桌面，而不是测试图。

## 功能

**协议与连接**

- mDNS 广播 `_opensidecar._tcp`，TXT 携带 `id` / `pv=3`；`installId` 持久化落盘，改名不会换身份，Mac 端可把它记为同一台设备
- 网络感知：Wi-Fi 开关、DHCP 换地址后 2.5 秒内重新注册，不留下无法移除的僵尸实例
- TCP 9000 监听，接收端先发 `hello`；`welcome` / `streamConfig` 协商；4 字节大端长度分帧，正确处理半包与粘包
- pv3 启发式 demux 与帧头 telemetry 剥离；`ping`/`pong` 时钟同步、2 秒保活、5 秒 liveness watchdog
- `kf` 关键帧请求、`sleeping` / `closing` 生命周期消息、旋转时在活连接上重发 `hello`
- 单发送端会话：新连接建立即替换旧连接，同时重置解码器与光标去重状态

**显示与解码**

- Annex B HEVC → NDK `OH_VideoDecoder`（真机为 `OMX.hisi.video.decoder.hevc`）→ XComponent surface 直出
- 首帧到达后才启动解码器，避免空队列让 Native 侧条件变量永久停摆
- 光标 sprite：`cursorImg` 的 base64 PNG 解码为 PixelMap，按 `nw/nh/ax/ay` 用 XComponent 的 `.overlay()` 绘制——surface 由独立 compositor 合成，普通 Stack 兄弟节点盖不住它
- UDP 9001 光标快通道：`s` 序列号去重、首包经 TCP 回 `cursorAck`、环回拨号目标自动跳过并回退 TCP 光标帧

**输入回传**

- 单指点击 / 拖拽、双指滚动，坐标归一化到 0..1 视频空间；手势状态机对齐上游实现，保证 `began` 在所有退出路径都有配对
- `touch.t` 使用 sender 时钟，取最小 RTT 样本计算偏移
- 协议层已支持 `pencil` / `proximity` 消息，但当前 SDK 的 `TouchObject` 没有压感 / 倾斜 / 悬停数据源，**不会**用手指触摸伪造手写笔数据

**应用形态**

- idle / streaming 双态界面；推流时沉浸式全屏、隐藏系统栏、保持屏幕常亮
- 横竖屏自适应（Navigation 固定 Stack 模式），XComponent 常驻且尺寸恒定，避免 surface 反复重建
- 设置页：设备名、性能浮层、调试控制台、日志、关于；深浅双主题；简体中文 / 英文 / 日文 / 韩文四语，其余系统语言回落英文
- 版本号从应用包读取（`1.0.0 / 100100`），不写死在代码里

## 工作原理

```
Mac（上游 OpenDisplay 发送端，Wi-Fi 模式未改动）    鸿蒙设备（本仓库）
CGVirtualDisplay → ScreenCaptureKit
  → VideoToolbox HEVC（硬件、实时、无 B 帧）
  → TCP [4 字节长度][Annex B 帧]   ═══════════════→  :9000  ReceiverSession
                                                          ├─ 分帧 / demux / telemetry
  ← JSON: hello / touch / scroll / ping / kf  ═══           ├─ OH_VideoDecoder (NDK)
  ← UDP :9001  cursor / cursorAck             ═══           └─ XComponent + overlay 光标
  → CGEvent 注入（点击 / 拖拽 / 滚轮）
```

**接收端监听、发送端连接**是 pv3 最关键的拓扑约定，本项目没有改动它：正因为接收端始终是监听方，Wi-Fi（拨发现地址）与 USB 隧道（拨转发端口）走的是同一条代码路径。

| 模块 | 职责 |
|---|---|
| `ets/probe/ReceiverSession.ets` | pv3 会话状态机：分帧、握手、控制消息、光标、遥测 |
| `ets/probe/MdnsProbe.ets` | Bonjour 注册与网络变化重注册 |
| `ets/probe/DeviceIdentity.ets` | 持久化 `installId`，统一 mDNS TXT 与 `hello.id` |
| `ets/probe/DecoderBridge.ets` · `cpp/hevc_decoder.cpp` | ArkTS ↔ NDK 解码桥，AVCodec + surface 输出 |
| `ets/protocol/TouchGestures.ets` · `FrameTelemetry.ets` | 手势状态机与帧级遥测，可脱离设备离线单测 |
| `ets/pages/Index.ets` · `ets/view/` | 双态 UI、设置页、光标 overlay、调试控制台 |
| `ets/common/I18n.ets` · `resources/*/element/string.json` | 四语字符串与统一查找路径 |

完整线上格式、消息全集与版本演进规则以上游 [PROTOCOL.md](https://github.com/peetzweg/opendisplay/blob/main/PROTOCOL.md) 和 [COMPATIBILITY.md](https://github.com/peetzweg/opendisplay/blob/main/COMPATIBILITY.md) 为准。

## 快速开始

### 环境要求

- 鸿蒙设备：HarmonyOS 26.0.0（API 26）及以上，仅 `arm64-v8a`
- Mac：上游 [OpenDisplay 发送端](https://github.com/peetzweg/opendisplay/releases/latest)（Wi-Fi 模式即可），macOS 14+
- 两端在同一局域网；Mac 需授予「屏幕录制」「辅助功能」「本地网络」权限
- 从源码构建：DevEco Studio 26.0.0 / HarmonyOS SDK API 26

### 方式 A：下载发布包（需自签）

从 [Releases](https://github.com/mengyuefeitian/opendisplay-harmony/releases/latest) 下载 `opendisplay-harmony-1.0.0-unsigned.hap`。**未签名 HAP 不能直接安装**：HarmonyOS 的签名档（`.p7b`）同时绑定 bundleName 和调试设备 UDID，随手找一份证书签一下装不上。

两条自签路径：

1. **从源码自签（推荐）**：克隆仓库 → `cp harmony/build-profile.json5.example harmony/build-profile.json5` → DevEco 打开 `harmony/` → `File > Project Structure > Signing Configs` 勾选 **Automatically generate signature** → `Build > Build Hap(s)` → `hdc install -r <entry-default-signed.hap>`。注意 `products[].signingConfig` 必须引用 `signingConfigs` 的 name，否则只产出 unsigned 包并报 `9568320`。
2. **对已下载 HAP 重签**：需要 bundleName 为 `com.OpenDisplay.xiaoan` 且包含你设备 UDID 的 profile；若该包名已被其他账号占用，先改 `harmony/AppScope/app.json5` 的 `bundleName` 再构建。

> 包名自 v1.0.0 起为 `com.OpenDisplay.xiaoan`，对应 AGC app_id `6917624150341352740`（写在 `entry/src/main/module.json5` 的 metadata）。重新生成证书 / profile 时，bundleName 必须与这里逐字符一致，包括大小写；AGC 侧的应用也要用同一包名创建。

> 从 v0.1.0 升级必须先卸载旧版：v0.1.0 的 versionCode 是 `1000000`，v1.0.0 是 `100100`，直接覆盖安装会报 `9568263 install version downgrade`。

### 方式 B：从源码构建

```bash
git clone https://github.com/mengyuefeitian/opendisplay-harmony.git
cd opendisplay-harmony
cp harmony/build-profile.json5.example harmony/build-profile.json5
```

命令行构建（无需打开 IDE，签名配置仍需先在 DevEco 生成一次）：

```bash
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export PATH=/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH
cd harmony && hvigorw assembleHap --mode module -p product=default --no-daemon
```

`harmony/build-profile.json5` 含本机签名口令与 `~/.ohos/config` 下的绝对路径，已被 `.gitignore` 排除，**不要提交**。

### 连接

1. 打开鸿蒙端 App，它会自动注册 mDNS 并监听 9000，无需点任何按钮
2. 在 Mac 端 OpenDisplay 的 Connection 菜单里选中该设备（首次需手动点一次；被加入其记住设备列表后可零点击自动连）
3. 按提示授权屏幕录制 / 辅助功能，把窗口拖到新出现的扩展屏

**看不到设备？** 依次确认：两端同一 Wi-Fi、双方「本地网络」权限、Mac 的网络代理旁路包含设备网段（上游客户端遇到代理会走 `direct=false`）、以及 `dns-sd -B _opensidecar._tcp` 能否扫到服务。

## 构建与测试

```bash
./tests/run.sh                                      # 生产状态机离线编译 + 25 个单测
node tools/pv3-probe.cjs --hdc                      # 对 hdc / loopback 隧道做 pv3 握手探针
node tools/pv3-probe.cjs --hdc --mbps 40 --seconds 20   # 定速吞吐压测
```

- `tests/run.sh` 把生产代码 `TouchGestures.ets` / `FrameTelemetry.ets` 用 DevEco 自带的 tsc 以 `--strict` 编译成 CJS 再跑断言，不需要设备、不需要 DevEco 工程构建、不需要网络；类型错误会直接让测试失败。
- `tools/pv3-probe.cjs` 扮演 sender，验证一条 TCP 隧道能否承载推流（判读口径：Best 18 / Balanced 10 / Fast 6 Mbps，隧道需留 2 倍余量）。压测帧不含起始码，进不了解码器，不会污染接收端状态。

当前 `tests/run.sh` 结果：TouchGestures 12/12、FrameTelemetry 13/13，**25/25 PASS**。

## 当前状态与已知限制

| 项 | 状态 |
|---|---|
| 版本 | 鸿蒙端 v1.2.0（`100120`），bundleName `com.OpenDisplay.xiaoan`（AGC app_id `6917624150341352740`） |
| 端到端 | 真实 Mac OpenDisplay v1.31.0 真机联调通过（2026-12-08） |
| 发布物 | 两端安装包见页面顶部徽章，点开即直链下载；历史版本在 [Releases](https://github.com/mengyuefeitian/opendisplay-harmony/releases)。macOS DMG 每个版本一个独立 release，鸿蒙为未签名 HAP |
| 发布命名 | tag 与标题统一为 `MacOS-V1.32.6` / `Harmony-V1.2.0`，标题只写版本号；正文只写总结，逐版明细见 [更新日志](docs/changelog.md) |
| 离线单测 | 25/25 PASS |

已真机验证的链路：mDNS 发现 → `hello` / `welcome` / `streamConfig` 握手 → HEVC 1024×2288@60fps → 解码器 running、解码错误 0、显示真实 Mac 桌面；`cursorImg` 与 UDP 9001 光标通道被真实客户端确认。

**发布约定**（2026-12-11 起）

- **tag 与标题**：`MacOS-V1.32.6` / `Harmony-V1.2.0`，标题只有版本号，不加功能描述 —— 列表里一眼能扫完；
- **正文只写总结**：新增 / 修复 / 变更，一条一句，不写"上一步改错、这一步修回来"这类中间反复；
- **逐版明细进 changelog**：[`docs/changelog.md`](docs/changelog.md) 记录每个版本的提交级变更与原因；
- **两端可分开发布**：一个 release 里也可能同时带另一端的包，所以网页上的最新版由 workflow 按**资产类型**识别（`.dmg` / `.hap`），不看 tag、不看标题。

**已知限制（如实列出）**

- 仅 HEVC（`hello.videoCaps` 只声明 `hevc`），H.264 回退未实现
- 仅 `arm64-v8a` + API 26+；未签名发布需自签，暂无应用市场分发（隐私政策、权限声明、上架材料均未准备），仅供开发者自行安装试用
- USB / hdc 有线通道依赖 Mac 发送端新增传输支持，上游提案见 [peetzweg/opendisplay#148](https://github.com/peetzweg/opendisplay/issues/148)。最新的 macOS 发送端 DMG 与鸿蒙 HAP 见页面顶部徽章，可直接下载；历史版本在 Releases。两者都是 **ad-hoc 签名的本地开发版**（macOS 端 arm64 / macOS 14+），不是正式发行版，正式分发仍需上游 Developer ID 签名与公证
- 未做：手写笔压感 / 悬停事件源、后台长时保活、画质与分辨率档位、镜像模式、多设备、`.onMouse` 间接指针
- 没有音频转发——上游本身就把它列为 *Out of scope*；硬件键盘透传、右键 / 多指手势同样上游未做，需要先与上游确认再动协议，不建议单方面扩展 wire format
- **关于键鼠**：Mac 本地的键盘 / 鼠标 / 触控板由 macOS 原生路由到扩展屏窗口，本来就不经过本协议；接收端只负责触摸与滚动回传。协议里没有键盘消息 ≠ 不能用键盘

## 目录结构

| 路径 | 内容 |
|---|---|
| `harmony/` | HarmonyOS 接收端工程（ArkTS + NDK，DevEco / hvigor 构建） |
| `tests/` | 离线单测与运行脚本 |
| `tools/` | `pv3-probe.cjs` 链路探针 |
| `design/` | 设置页视觉稿（HTML） |
| `feasibility-report.html` | 早期可行性报告 |
| `dist/` | 本地构建产物（未签名 HAP，不入 git） |
| `LICENSE` | GPL-3.0 许可证全文 |
| `NOTICE` | 上游版权、衍生与修改声明 |

`macos/` 是上游 OpenDisplay 的本地独立 clone，仅用于联调与本地构建，**不在本仓库内**（已被 `.gitignore` 排除）；其源码仍归上游仓库所有，同样适用 GPL-3.0。

## 与上游的关系

- 独立实现的第三方接收端，**非官方、无关联、未获背书**；上游 [README](https://github.com/peetzweg/opendisplay#third-party-projects) 对第三方实现的要求是问题报在自己的仓库，本项目照此执行
- 遵循上游 `PROTOCOL.md` pv3 与 `COMPATIBILITY.md`，未改动「接收端监听、发送端连接」的拓扑；Wi-Fi 下 Mac 端无需任何改动（USB / hdc 通道除外，见[已知限制](#当前状态与已知限制)）
- 手势状态机、光标几何换算、设备身份持久化等设计参考了上游 Android / iOS 接收端实现（同为 GPL-3.0）；本仓库未逐字复制上游 Swift / Kotlin 源文件
- OpenDisplay 名称与商标仅用于说明兼容性，不作为对本项目的背书

## 贡献

Issues 与 PR 欢迎，尤其欢迎真机在不同鸿蒙机型上的兼容性反馈。几点约定：

- 涉及 `TouchGestures` / `FrameTelemetry` 的改动先跑 `./tests/run.sh`
- 涉及捕获、解码、传输、呈现的改动，请在 PR 里附真机型号、帧率、延迟、解码错误数
- 协议相关改动必须说明与上游 pv3 的兼容性；不要单方面扩展 wire format
- 提交信息使用 [Conventional Commits](https://www.conventionalcommits.org/)（`feat:` / `fix:` / `docs:` …）

## 许可

本仓库整体按 **GNU General Public License v3.0（GPL-3.0）** 发布，**与上游 OpenDisplay 采用同一许可证**。

- 上游作品：[OpenDisplay](https://github.com/peetzweg/opendisplay)，Copyright (c) 2026 **Philip Poloczek**
- 本仓库新增代码：Copyright (c) 2026 **opendisplay-harmony contributors**
- 完整许可文本见 [LICENSE](LICENSE)（GPLv3 全文，与上游仓库的 `LICENSE` 一致）；上游版权、衍生关系与修改声明见 [NOTICE](NOTICE)

按 GPL-3.0 与上游要求：

1. 保留上游原始版权与许可声明，不以任何形式暗示官方身份或上游背书；
2. 本项目作为基于上游 pv3 协议规范的独立实现 / 适配，整体以同一许可证发布，**不对上游代码施加任何额外限制**；
3. 你可以自由使用、研究、修改和再分发（包括商业用途）；分发修改版或二进制（HAP / DMG）时必须继续以 GPL-3.0 开源、保留上述声明，并提供对应源码（Corresponding Source）——本仓库源码树即为其对应源码，macOS 发送端的对应源码见上游仓库；
4. 上游 v0.4.x 及更早版本为 MIT 许可，本项目对齐的是 pv3 时期的 GPL-3.0 版本；
5. 本软件按「现状」提供，**不提供任何担保**，详见许可证第 15、16 节。

---

*关键词：HarmonyOS 扩展屏、鸿蒙副屏、OpenDisplay 接收端、Sidecar 开源替代、pv3、HEVC、Bonjour / mDNS、Mac 第二显示器。*
