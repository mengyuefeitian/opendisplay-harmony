# OpenDisplay HarmonyOS POC

先在 POC 验证可行性报告里的三件事，随后推进到阶段 1（实时收流）与阶段 2（输入回传 / 光标通道）。**仍不铺完整业务代码，只做协议链路验证**：

1. `@ohos.net.mdns` 能否注册 `_opensidecar._tcp` 并被 Mac 版 OpenDisplay 发现；
2. NDK `OH_VideoDecoder` 能否吃 Annex B HEVC 裸流并零拷贝输出到 XComponent；
3. 真实码流（1052×2288 @60fps HEVC）下解码吞吐与耗时口径。

进度：POC 三项 ✅ / 阶段 1 实时收流 ✅ / 阶段 2 输入回传与光标通道 ✅。见文末各阶段实测。

工程目录：`harmony/`。目标 SDK：HarmonyOS 26.0.0（API 26），DevEco Studio 26.0.0。

本项目是 [peetzweg/opendisplay](https://github.com/peetzweg/opendisplay) 的 HarmonyOS 接收端实现，按 **GPL-3.0** 发布（与上游一致），协议遵循上游 `PROTOCOL.md` 的 pv3。

## 从源码构建（第一步：复制签名模板）

仓库**不含** `harmony/build-profile.json5` —— 该文件里有本机签名口令和 `~/.ohos/config` 下的绝对路径，已被 `.gitignore` 排除。首次构建前：

```bash
cp harmony/build-profile.json5.example harmony/build-profile.json5
```

然后用 DevEco 打开 `harmony/` 生成签名，见下节。

## 安装（Release 提供未签名 HAP，需自签）

每个版本在 [Releases](https://github.com/mengyuefeitian/opendisplay-harmony/releases) 提供
`opendisplay-harmony-<version>-unsigned.hap`。**未签名 HAP 不能直接安装**：HarmonyOS 的签名档
（`.p7b`）同时绑定 bundleName 和调试设备 UDID，随手找个证书签一下装不上。

两条路：

**A. 从源码自签（推荐，最省事）**

```bash
git clone https://github.com/mengyuefeitian/opendisplay-harmony.git
cd opendisplay-harmony
cp harmony/build-profile.json5.example harmony/build-profile.json5
```

DevEco 打开 `harmony/` → `File > Project Structure > Signing Configs` → 勾选
**Automatically generate signature** → 登录华为开发者账号。DevEco 会为**你自己的设备**生成
p7b，然后 `Build > Build Hap(s)` 装机即可。

**B. 对已下载的 HAP 重签**

需要一份与你设备 UDID 匹配、且 bundleName 为 `com.opendisplay.harmonypoc` 的 profile。
若该包名已被其他账号在 AppGallery Connect 占用、无法建记录，先改
`harmony/AppScope/app.json5` 的 `bundleName` 再签名构建。

环境要求：HarmonyOS 26.0.0（API 26）及以上，仅 `arm64-v8a`。POC 阶段不做分发合规工作
（隐私政策、权限声明、应用市场上架均未准备），仅供开发者自行安装试用。

## 当前状态

已签名、已装机、已启动：

```
harmony/entry/build/default/outputs/default/entry-default-signed.hap   5.73 MB
  ├─ libs/arm64-v8a/libopendisplay_native.so
  └─ resources/rawfile/hevc_1052x2288.h265
```

2026-12-08 16:53 用 `hdc install -r` 装入真机 `4VF0225722012322`，`aa start` 拉起成功。POC 三项与阶段 1 联调均已完成，详见下方实测结果。

## 一、签名配置（关键：product 必须引用 signingConfigs）

DevEco 勾选自动签名后，证书材料写入 `~/.ohos/config/`，配置段写入 `harmony/build-profile.json5` 的 `app.signingConfigs`。**但光有 `signingConfigs` 不够**——`app.products` 里必须显式引用：

```json5
"products": [
  {
    "name": "default",
    "signingConfig": "default",   // ← 漏掉这行，SignHap 不会执行
    ...
  }
]
```

漏掉时症状：DevEco 显示签名配置正常、p7b 也已生成，但 Build 只产出 `entry-default-unsigned.hap`，部署报 `Install Failed: error: 9568320 / no signature file`。构建日志里看不到 `SignHap` 任务即可确认。

未复用 LumiBox 的签名证书：debug p7b 绑定 bundleName，跨应用无效；且证书密码不应复制进新工程。重新签名步骤：

1. DevEco 打开 `harmony/`，`File > Project Structure > Project > Signing Configs`；
2. 勾选 **Automatically generate signature**，登录华为开发者账号；
3. 确认 `build-profile.json5` 的 product 有 `signingConfig` 字段；
4. `Build > Build Hap(s)`，产物应为 `entry-default-signed.hap`；
5. 装机：

```bash
/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc install -r <entry-default-signed.hap>
```

## 实测结果（2026-12-08 16:55，真机 4VF0225722012322）

| 探针 | 实测 | 判定 |
|---|---|---|
| ① mDNS | App 显示注册成功，`id=b850332f-87e7-44e3-b385-8be12f2573d1, pv=3`；Mac 本机 `dns-sd -B _opensidecar._tcp` 扫到 `OpenDisplay-POC-b850332f` | ✅ 零配置发现成立 |
| ② 解码上屏 | `OMX.hisi.video.decoder.hevc`，running，推入 118 / 渲染 120，解码错误 0，XComponent 正常出运动画面 | ✅ Native 解码 + Surface 上屏打通 |
| ③ 延迟 | avg 68.76 / p95 72.98 / max 92.08 ms | ⚠️ 需正确解读，见下 |

**~70ms 不是纯解码耗时，是管线停留时间。** 测量口径是 `PushInputBuffer → OnNewOutput`。2026-12-08 17:22 做了对照实验推翻了早先"B 帧重排序"的归因：

| 码流 | paced 喂帧 | avg / p95 / max (ms) |
|---|---|---|
| `has_b_frames=2`（`I B B B P...`） | 60fps 节流 | 68.76 / 72.98 / 92.08 |
| `bframes=0`（`I P P P...`） | 60fps 节流 | 67.27 / 70.55 / 84.84 |
| `bframes=0` | 满速喂帧 | 160.06 / 469.02 / 502.81 |

B 帧有无几乎不影响延迟（67ms vs 68ms），说明 67ms 与重排序无关。满速喂帧反而飙升到 160ms，因为 input buffer 数量有限，排队等待 domin 了测量值。**结论：这个口径测的是帧在缓冲队列里的停留时间，不是解码器执行时间，无法与 iPhone `dec50≈3ms` 直接比较。** 要测纯解码执行耗时，需改用解码器侧时间戳或 `OnNewOutput` 间隔（吞吐倒数），当前 POC 未实现——这是遗留的测量口径问题，不是性能问题。

**吞吐指标达标，这才是能撑 60fps 的证据。** 60fps 节流喂帧下 120 帧全部渲染、0 丢帧、0 错误。若解码跟不上，队列会持续堆积并最终丢帧，实测没有。

**`1152×2288` 是 stride 对齐，不是分辨率错。** 源文件 `ffprobe` 为 `1052×2288`，解码器上报的是硬件 buffer 的对齐宽度。对照码流 `hevc_1052x2288_nob.h265`（4.3MB）保留在 rawfile 供复现实验。

## 二、验证步骤与判据

打开 App 后从上到下三个区域对应三个探针。

### ① mDNS 注册

点「注册 _opensidecar._tcp (端口 9000)」。

- **成功**：状态显示「注册成功」，TXT 里 `id` 为 UUID、`pv=3`；Mac 版 OpenDisplay 的连接下拉菜单应出现 `OpenDisplay-POC-xxxxxxxx`。
- **失败**：记下 `code=...` 错误码。这是本次评估最需要拿到的实测数据。
- **降级判断**：失败不影响后两项；协议允许手动输入 `MacIP:9000` 直连。

### ② HEVC 解码上屏

先点「探测 HEVC 能力」看解码器名称，再点「加载码流」，最后点「开始解码」。

- **成功**：黑色 XComponent 区域出现持续运动的测试画面。
- **失败**：`probeNote` 会显示 `init` 或 `start` 的返回码；用 `hdc logcat -s ODHevcProbe` 看 NDK 侧日志。

### ③ 解码性能

解码开始后每 0.5 秒刷新一次指标：

| 指标 | 达标线 | 说明 |
|---|---|---|
| `p95Ms` | ≤ 6 ms | 对齐 iPhone 参考实现 `dec50 ≈ 3ms` |
| `framesRendered` | 持续增长至 120 | 码流为 2 秒 × 60fps |
| `decodeErrors` | 0 | 非 0 说明参数集或喂帧方式有问题 |
| `width × height` | 1052 × 2288 | 流变化回调上报的实际尺寸 |

若 `p95Ms` 落在 6–16 ms：可用，但需要在正式版通过 `hello.videoCaps` 上报更小的解码上限，让 Mac Sender 降分辨率。
若 > 16 ms：该芯片不适合 60fps HEVC，方案要改走 H.264 或降帧率。

## 三、命令行重建

```bash
cd harmony
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export PATH=/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH
hvigorw assembleHap --mode module -p product=default --no-daemon
```

两个环境变量都不能省：

- 系统 `java` 是 **1.8**，DevEco 26 需要内置 **JDK 25**（`Contents/jbr`）；
- `DEVECO_SDK_HOME` 为空会直接报 `Invalid value of 'DEVECO_SDK_HOME'`。

## 四、实现要点与踩坑记录

这些是构建过程中被编译器逐条纠正出来的，后续改代码时不要踩回去：

| 事项 | 正确做法 |
|---|---|
| 自动签名不生效 | `app.signingConfigs` 之外，`app.products[].signingConfig` 必须引用它，否则只产出 `entry-default-unsigned.hap`，装机报 9568320 |
| 新版解码回调 | `OH_VideoDecoder_RegisterCallback` 收 `OH_AVCodecCallback`（`OH_AVBuffer`）；旧 `SetCallback` 收 `OH_AVCodecAsyncCallback`（`OH_AVMemory`），两者签名不兼容 |
| 喂帧 | `OH_AVBuffer_SetBufferAttr` 写属性，再 `OH_VideoDecoder_PushInputBuffer(codec, index)` |
| Surface 绑定 | `OH_NativeWindow_CreateNativeWindowFromSurfaceId` 收 `uint64_t`，而 XComponent 返回十进制 `string`，NAPI 桥接里用 `strtoull` 转换 |
| Annex B 拆帧 | 按 access unit 拆（VPS/SPS/PPS/IDR 同一帧），不能按 start code 逐 NALU 拆 |
| 低延迟 | `OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY = 1`（API 12+） |
| NDK 链接库 | `libnative_media_vdec.so` + `libnative_media_codecbase.so`，**不是** `libnative_media_avcodec.so` |
| mDNS TXT | `ServiceAttribute.value` 是 `number[]`，字符串需显式 UTF-8 编码 |
| ArkTS 导入 | 用 `@kit.AbilityKit` / `@kit.ArkUI` 统一入口，旧 `@ohos.app.ability.common` 只有默认导出 |

## 五、阶段 1 实时收流联调（2026-12-08 17:10 完成）

已实现并真机验证：TCP 9000 监听 → 接收端先发 `hello` → 收 `welcome`/`streamConfig` → 4 字节大端长度前缀拆帧（含半包/粘包）→ section 4 启发式 demux → 剥离 telemetry prefix → Annex B access unit 直送 Native 解码器 → XComponent 上屏。2 秒 ping 保活与 5 秒 liveness watchdog 也已接上。

验证方式：本机最小 sender 连真机 `192.168.10.100:9000`，按 pv3 协议发完整握手与 118 帧 HEVC 码流。

| 项目 | 实测 |
|---|---|
| `hello` | 正确发出，`id` 与 mDNS TXT 完全一致，`pv=3`，videoCaps 只报 HEVC |
| `welcome` / `streamConfig` | `pv=3, min=1` / `hevc 1052x2288@60`，解析正常 |
| 视频帧 | 推入 118 / 渲染 120，解码错误 0，XComponent 出彩色运动画面 |
| 控制帧 | 2（welcome + streamConfig），ping 每 2s 稳定发出 |
| 延迟 | avg 89.40 / p95 119.62 / max 406.39 ms |

延迟包含网络传输 + 缓冲队列停留 + 时钟等待（17:22 对照实验已排除 B 帧重排序归因），**不是纯解码耗时**，不能与 iPhone `dec50≈3ms` 直接比较。

App 打开后自动注册 mDNS 并监听 9000，无需手动点按钮；按钮保留用于手动重启会话。

**阶段 1 踩坑（勿踩回去）**：

1. `hello` 是**接收端发给 sender 的第一条消息**，不是收 sender 的 hello。发不出 hello，sender 不会创建虚拟屏。
2. `hello.id` 必须等于 mDNS TXT `id`，用 `DeviceIdentity` 单例保证一致。
3. live 模式**不能在首帧到达前 `start()` 解码器**：`OnNeedInput` 在空队列时直接返回会让解码器永久停摆。改为首帧到达后启动，并在 Native 侧用条件变量等待。
4. ArkTS 严格模式：对象字面量必须对应显式声明的 interface，数组字面量元素类型必须可推断。
5. `TCPSocketServer.on('connect')` 回调参数是 `TCPSocketConnection`，`on('message')` 给的是 `SocketMessageInfo.message: ArrayBuffer`。

## 六、阶段 2 输入回传与光标通道（2026-12-08 17:20 完成）

### 已实现

| 能力 | 实现位置 | 协议依据 |
|---|---|---|
| 触摸回传 | `Index.handleTouch()` → `ReceiverSession.sendTouch()`，normalized 0..1 视频坐标，began/moved/ended/cancelled | 6.1 / 7 |
| 双指滚动回传 | 两指 `TouchType.Move` 时算 video pixels 位移，自然滚动符号 | 6.1 / 7 |
| 时钟同步 | `ping`/`pong` NTP 式偏移，取最小 RTT 样本，`touch.t` 用 sender 时钟 | 8.1 |
| 光标 UDP 通道 | 绑定 UDP 9001，`hello.cursorPort=9001` 广播；`s` 序列号去重；首包经 TCP 回 `cursorAck`；TCP `cursor` 帧共享同一 tracker | 6.3 |
| 旋转重 hello | `display.on('change')` + 200ms debounce，在活连接上重发 `hello` | 6.1 / 6.7 |
| 屏幕常亮 | `window.setWindowKeepScreenOn(true)`，App 启动时设置 | — |
| 关键帧请求 | `sendKeyframeRequest()` 发 `{"type":"kf"}`，解码失步时可用 | 5.3 |

**方向纠正**：UDP 9001 是 **Mac（sender）→ 鸿蒙（receiver）**，不是回传。接收端绑定监听并在 `hello` 里广播端口；sender 不可达时自动回退到 TCP 光标通道。

**hdc 通道没有 UDP**：`hdc fport` 只转发 TCP，所以线缆下 `127.0.0.1:9001` 永远收不到 `cursorAck`。
早期实现每次 `hello`（接收端几秒一次）都重拨一遍，等满 3 秒 ack 超时再关，日志里就是
`cursor channel ready` / `no ack after 3s` 无限交替。现在 `openCursorChannel` 认出环回拨号目标
（`isLoopbackHost`）就直接跳过，光标继续走 TCP，只在切换时写一行说明。

### 真机实测（`/tmp/mock_sender2.py` + `uinput -T` 触摸注入）

| 项目 | 实测 | 判定 |
|---|---|---|
| `hello.cursorPort` | `9001`，与 UDP 实际绑定一致 | ✅ 能力广播正确 |
| UDP 光标 | s=1/2/3 位置数据报到达，重发 s=1 陈旧包被去重（丢弃计数=1），TCP s=4 被接受 | ✅ 序列号去重生效 |
| `cursorAck` | 首个 UDP 数据报后经 TCP 发出 | ✅ 送达确认成立 |
| 触摸回传 | 注入单指点击/拖动，收到 13 条 `touch`，phase 与归一化坐标正确（x/y 0..1） | ✅ 回传链路打通 |
| 双指滚动 | 代码路径已实现并与 touch 共用 `sendJson`；`uinput -T` 无法真并发双指，未做真机注入验证 | ⚠️ 待真实双指复验 |
| 旋转重 hello | 回归中观测到第二次 `hello`（panel 尺寸变化触发），sender 幂等处理 | ✅ 活连接重协商生效 |
| 保活 | 每 2s ping 稳定，5s watchdog 未误触发 | ✅ |

`hello` 实测还带上了 `panel: {pixelsWide:1276, pixelsHigh:2848, scale:2.975, pointsWide, pointsHigh}`，符合 6.7 的 sender 桌面决策输入。

### 阶段 2 踩坑（勿踩回去）

1. `UDPSocket.on('message')` 给 `SocketMessageInfo`，消息是 `ArrayBuffer`，需 `new Uint8Array(info.message)` 再 `TextDecoder.decodeToString()`。
2. UDP 序列号 tracker 在**每次新 TCP 连接**和**每个新 UDP flow**都要重置；TCP 与 UDP 的 `cursor` 共享同一去重状态。
3. ArkUI 组件 `onTouch` 的坐标是相对组件的 vp 值，除以 `onAreaChange` 拿到的组件宽高做归一化；不要声明 `Touch[]` 类型（ArkTS 无此全局类型），让 `event.touches` 走推断。
4. 触摸注入用 `hdc shell "uinput -T -d X Y"` / `-u X Y`；`input` 命令在此设备不存在。双指无法用 uinput 并发注入。
5. 光标数据报手册褶：只有 `cursor` 走 UDP，`cursorImg`（PNG sprite）必须留在 TCP。

### 未做（阶段 3）

- 手写笔 `pencil`/`proximity` 回传（pv3，鸿蒙触控笔 API 需单独接）；
- USB 通道（`hdc fport tcp:9100 tcp:9000`，不是零配置，建议二期）；
- 光标 sprite（`cursorImg`）渲染 —— 当前只收位置，不画系统光标；
- 后台长时保活（当前只做屏幕常亮，切后台仍可能被冻结）。

## 七、真实 Mac 版 OpenDisplay 端到端联调（2026-12-08 17:45 通过）

前面各阶段的推流都用 `/tmp/mock_sender*.py` 自写 sender。本节是**用真正的 `/Applications/OpenDisplay.app`（com.peetzweg.opensidecar.mac v1.31.0）完成的端到端验证**，不再自证。

### 联调环境与两个前置修复

1. **代理旁路**：Mac 的 Wi-Fi / Ethernet 都开了 `127.0.0.1:1080` 代理，原旁路只有 `10.0.0.0/8`，不含真机所在的 `192.168.10.0/24`。OpenDisplay 日志实测警告 `connection path ... direct=false / goes through a proxy`。已用 `networksetup -setproxybypassdomains` 在保留原 4 条的基础上追加 `192.168.10.0/24`（Wi-Fi 与 Ethernet 均加）。
2. **GUI 触发连接**：OpenDisplay 发现接收端后**不自动连接**，必须在菜单里手动点实例名。沙箱内 AppleEvent 被 `-10004` 拒绝；用 `macos-native-bridge` 技能的非沙箱桥接 app 可绕过，但该 app 还需一次**辅助功能（Accessibility）授权**（与 Automation 授权是两层）。本次由用户手动点菜单完成连接。

恢复代理旁路的命令（如需还原）：
```bash
networksetup -setproxybypassdomains "Wi-Fi" localhost 127.0.0.0/8 ::1 10.0.0.0/8
networksetup -setproxybypassdomains "Ethernet" localhost 127.0.0.0/8 ::1 10.0.0.0/8
```

### 实测结果（双方日志交叉验证）

Mac 端 `~/Library/Logs/OpenDisplay/opendisplay.log`：
```
status: Waiting for the device to connect…
connection ready to OpenDisplay-POC-54860942
connection path ... en1 wired=false direct=false
phone hello: panel 1276x2848 @2.975 points 1276x2848
cursor channel ready: udp 192.168.10.100%en1:9001
cursor channel confirmed by the receiver          ← 我们回的 cursorAck 被真实客户端确认
virtual display created: id=8 716x1600pt @2x
virtual display promoted from 1432x3200 to 2552x5696
stream selected: HEVC 1024x2288 @60fps quality=best
encoder ready: 1024x2288 HEVC 18Mbps @60fps lowLatencyRC=true
capture started: ... mode extend localCursor=true
status: Extending to HarmonyOS (1024×2288)
```

真机端（App 界面 + 截屏）：
| 项目 | 实测 |
|---|---|
| mDNS | 注册成功 `_opensidecar._tcp`，`id=54860942-...`，`pv=3` |
| 握手 | `hello 已发`、`welcome pv=3,min=1`、`streamConfig hevc 1024x2288@60` |
| 解码器 | `OMX.hisi.video.decoder.hevc`，状态 **running**，输出 **1024×2288** |
| 帧 | 推入 37 / 渲染 37，解码错误 **0**；`首帧到达，解码器已启动` |
| 画面 | **XComponent 显示真实 Mac 桌面（macOS 风景壁纸）**，非测试图 |
| 阶段 1 帧计数 | 总 130 / 视频 80 / 控制 50，持续增长 |
| 光标 | `cursorimg received`，UDP 9001 数据报被真实客户端确认 |

**结论：可行性报告的三个验证点 + 阶段 1/2 的全部链路，在真实 Mac 客户端下端到端成立。** 鸿蒙设备可像 iPhone 一样被 OpenDisplay 识别为扩展屏。

### 本次踩坑（勿踩回去）

1. **benchmark 残留状态导致首次启动失败**：无 B 帧对照实验时给 `Index.autoStart()` 临时加过 `doLoadStream()+doStartDecode()`，恢复时若 App 未真正重启，旧 codec 处于 `start-failed` 态，`init()` 见 `codec_!=nullptr` 直接返回 0，后续 `start()` 拿到异常 codec 返回 `rc=-2`。**彻底 force-stop 后重启即恢复**，画面正常。判断法：真机探针 `probeNote` 应为 `首帧到达，解码器已启动`；若为 `解码器启动失败 rc=...` 先 force-stop 重启。
2. **App 重启后 Mac 不自动重连**：OpenDisplay 判定 `receiver app is gone`，结束会话并重新发现新实例（mDNS id 每次启动随机）。需用户重新点菜单连接。
3. **静态画面统计停滞属正常**：Mac 虚拟显示器静止壁纸时 HEVC 按需编码，几乎不产新视频帧，解码统计可能停在某个值不动；`videoFrames` 增长但 `stripTelemetry` 未找到 `00 00 00 01` 的帧（光标图/telemetry）不计入解码，非丢帧。
4. **hilog 抓取**：阻塞式 `hilog > file` 会被工具超时杀掉；用 `hilog -x`（一次性 dump）或 `hilog -a N`（head N 行）。本次因日志域/buffer 轮转未抓到新进程日志，最终以界面状态 + Mac 日志交叉验证代替。

## 八、无头 Mac（Mac mini）自动连接与 USB 通道评估（2026-12-08 18:05）

用户场景：Mac mini 无屏幕，无法手动点菜单连接；要求设备插数据线后打开 app 就自动连上并出画面。本节给出实测结论。

### 8.1 WiFi 自动连接：✅ 成立（无头场景可用，无需数据线）

OpenDisplay 有内建的自动重连机制，二进制里的 UserDefaults key：`autoConnectEnabled`、`wifiRemembered`、`wifiAutoConnectArmed`、`wifiAutoConnectDeadline`。

**实测**：只要设备服务名在 `wifiRemembered` 里（本机已含 `wifi:OpenDisplay-POC-54860942`），`pkill OpenDisplay && open -a OpenDisplay` 后：
```
17:54:35 WiFi discovery: browsing / found OpenDisplay-POC-54860942
17:54:38 status: Connected  → 17:54:40 Extending to HarmonyOS (1024×2288)
```
**全程零点击**。`autoConnectEnabled` 未在 plist 显式设置，默认即开启。

**前提/坑**：设备端 `DeviceIdentity.get()` 每次 App 冷启动都 `generateRandomUUID(true)`，服务名 `OpenDisplay-POC-<id前8位>` 随之变化。新名字不在 `wifiRemembered` 里 → 不自动连，必须手动点一次把它加入记忆。**要做到"打开 app 就自动连"，必须把随机 id 改成持久化 id**（如写 preferences，首启生成一次后续复用），这样服务名恒定，一次记忆永久自动连。这是当前代码的一个明确缺口。

### 8.2 USB 数据传输通道：✅ 通（hdc fport）

```
hdc fport tcp:9100 tcp:9000     # Mac 本地 9100 → 设备 9000
```
实测从 Mac 连 `127.0.0.1:9100` / `xiaoandeMac-mini.local:9100` 都收到完整 hello（389B，id/pv3/videoCaps/cursorPort 齐全）；模拟客户端发 `welcome` 后能正常收到 `ping`。**TCP over USB 数据面完全可用**。
- `10.43.200.38` / `192.168.10.143`（同一 .local 名的其他解析地址）连 9100 被拒——fport 只绑 127.0.0.1，这是正常的。
- **坑**：fport 通道与 WiFi 会话争抢设备端 9000 端口。设备端 `onConnected()` 里新连接会 `close()` 旧连接（PROTOCOL.md 规定 newcomer 取代 live sender），所以用 Python 探测 9100 会把 OpenDisplay 的会话踢掉，反之亦然。

### 8.3 USB 自动连接（dns-sd 桥接）：⚠️ 未打通，卡在 OpenDisplay 应用层

尝试方案：Mac 上 `dns-sd -R OpenDisplay-USB _opensidecar._tcp local 9100 id=<设备真实id> pv=3`，把 fport 通道伪装成一个可发现的接收端。

**已验证成立的部分**：
- 桥接服务能被 OpenDisplay 发现：`WiFi discovery: found OpenDisplay-POC-191bf18c, OpenDisplay-USB`
- 能自动连接（服务名在 `wifiRemembered` 里即可）：`status[wifi:OpenDisplay-USB]: Connected`，`connection path: lo0`
- TXT id 校验可满足：注册时用设备当前 hello.id 即可

**未打通的部分**：连接后反复 `watchdog: nothing from the phone for >5s` → `OpenDisplay-USB is silent`，日志里**没有 `phone hello:` 行**。

**已排除的变量**（都不是根因）：
1. 数据面：模拟客户端连同一 9100 能完整收发 hello/welcome/ping；
2. id 一致性：`dns-sd -L` 确认 TXT id = 设备 hello.id = `191bf18c-…`；
3. 系统代理：加 `*.local`/网段旁路无效，彻底关闭代理仍 silent（反而出现 `dial timed out in preparing`），已恢复原设置；
4. 地址解析：`.local` 与 `127.0.0.1` 都能读到 hello。

**剩余怀疑**：OpenDisplay 二进制里有 `cable path answered` / `probing cable paths now` / `no cable path answered` / `local wired path appeared` 一套**线缆路径探测**机制；它可能对回环(lo0)连接或"伪 WiFi 服务"有应用层过滤。这是闭源 app，无法确认，继续硬啃性价比低。

**结论与建议**：
- Mac mini 无头场景**优先走 WiFi**（8.1），把设备 id 改成持久化即可满足"打开 app 自动连"，不需要数据线；
- 数据线通道本身可用（8.2），但要做到"插线即自动出画面"，OpenDisplay 原生只支持 iOS usbmuxd 和 Android AOA，HDC 设备（`12d1:5000`）它只记 `USB device attached` 不发起连接；伪装方案卡在它的应用层探测，短期内不推荐作为主路径；
- 若必须 USB，正道是让设备端暴露 AOA 配件模式（HarmonyOS 无此能力）或改 OpenDisplay（闭源不可行），需重新评估。

**环境已复原**：`wifiRemembered` 恢复原始 3 项、代理恢复开启、代理旁路恢复原始 4 项、桥接 dns-sd 注册已停止。

### 8.4 上游 USB 接入机制源码分析（peetzweg/opendisplay main 分支）

查了上游源码，确认 iOS/Android 的 USB 接入是**两条完全不同的底层路径，但在上层归一**。这解释了为什么鸿蒙不能照抄任何一条。

**iOS —— usbmuxd（`Mac/Usbmux.swift`，306 行）**
- Mac 直连 `/var/run/usbmuxd` Unix socket，自己实现 plist 协议，不依赖 `iproxy`/libimobiledevice。
- 帧格式：`[UInt32 LE 总长][UInt32 LE ver=1][UInt32 LE type=8 plist][UInt32 LE tag][XML plist]`。
- 三个请求：`ListDevices`、`Listen`（订阅插拔）、`Connect(DeviceID, PortNumber)`。端口要网络字节序（`Int((port<<8)|(port>>8))`）。
- `Connect` 返回 Result=0 后，**同一个 socket 变成到 iOS 设备指定端口的透明字节管道**，usbmuxd 退场。OpenDisplay 用它连设备 9000，上层 pv3 一字不改。
- `UsbmuxDeviceWatcher` 长连接订阅 attach/detach；初始化时先 `ListDevices` 播种，避免 App 启动时设备已插着却要等下次插拔才被发现。设备友好名经 lockdownd 端口 62078 的 `GetValue(DeviceName)` 取（注意 lockdown 帧是大端长度，与 usbmuxd 的小端帧不同）。
- 只认 `ConnectionType == "USB"`，WiFi 配对设备交给 Bonjour 路径。

**Android —— AOA 配件模式（`Mac/USBAccessory.swift` 605 行 + `AccessoryLink.kt`）**
- 不用 adb、不用开发者模式。Mac 通过 IOKit `IOUSBHostDevice` 发三个 vendor control request：
  - `0xC0 / bRequest=51` GET_PROTOCOL（读 AOA 版本，stalled/0 = 不是 Android；被占用 = busy）
  - `0x40 / bRequest=52` SEND_STRING，index 0..5 发身份串：`OpenDisplay` / `OpenDisplay Receiver` / `Second display over USB` / `1` / `https://opendisplay.app` / `1`（null 结尾）
  - `0x40 / bRequest=53` START —— 设备**脱离总线再重枚举**为 `18d1:2d00`（或开了 USB 调试是 `2d01`），暴露一对 bulk IN/OUT。
- 重枚举后 Android 按 `accessory_filter.xml` 里 manufacturer/model 匹配，**自动拉起接收端 App**（首次会问一次"始终允许"）。设备端 `AccessoryLink.open()` 用 `UsbManager.openAccessory()` 拿到 fd，直接 `Os.read`/`FileOutputStream` 读写 bulk 端点。
- Mac 端 `AccessoryRelay`：`NWListener` 绑 `127.0.0.1:随机端口` → 自己 `NWConnection` dial 这个 loopback 端口 → 在 TCP socket 和 bulk pipe 之间双向泵字节。**一个 attachment = 一个会话**；结束靠 `device.reset()` 让手机退回普通 USB 模式，设备端读到 EIO 即知会话结束。
- 两个工程细节：① 设备内核保持一个 16KB OUT 请求在飞，写操作若停在包边界而非请求边界会挂住，所以每个这样的写后面补一个 **zero-length packet**；② 设备端 `PacketInputStream` 按整包 16KB 读，0 字节读是 zero-length packet 不是 EOF。
- 锁屏的 Pixel 会忽略 START，所以握手每 2s 重试直到重枚举或超时（10s），解锁后几秒内就能连上。`helloTimeout=30s` 覆盖冷启动 + 首次授权对话框。
- 设备靠 **USB serial number** 跨"普通模式 ↔ 配件模式"识别（重枚举后 VID/PID 变但 serial 不变），artifact 用 `aoa:<serial>` 当 udid。

**共同点（关键）**：两条路径最终都把 USB 字节流变成 Mac 上的 **loopback TCP socket**，然后交给同一个 `MacSender.connect()` 流程（`connectWired`）。`SenderTransport` 枚举只有三种：`.tcp` / `.usb(udid,port)`（usbmuxd）/ `.accessory(serial)`（AOA）。**上层 hello/welcome/streamConfig/HEVC 推流完全共用，USB 只是换了底层管道。**

**这解释了昨天桥接为什么 silent**：上游 AOA 的 loopback 是 Mac **自己 dial**（`MacSender` 内部直接 `connectWired`），根本不经过 mDNS 服务发现。我昨天伪造 `OpenDisplay-USB` 让 OpenDisplay "通过 WiFi 服务发现去连一个 lo0 地址"，触发了它的服务发现/代理判断/线缆探测（`cable path answered` / `probing cable paths`）整套应用层逻辑，才反复 silent。**问题不在 loopback 本身，在于让 OpenDisplay 误以为这是个 WiFi 设备。**

**对鸿蒙的判断**：HDC 设备（`12d1:5000`）既不会说 usbmuxd 的 plist 协议，也不会响应 AOA 的 51/52/53 控制请求切到 `2d00`，所以 OpenDisplay 的两条 USB 路径都不覆盖它。理论上可仿照 AOA 思路写一个 Mac 侧 relay 把 hdc fport 的 loopback 管道**直接注入 `MacSender`**（需要改 OpenDisplay 源码，它闭源；或自己实现 sender，工作量大）。上游是 GPL-3.0，若走自研 sender 需遵守开源义务。

## 九、第一个功能版本：WiFi 零点击自动连 + 光标 sprite 渲染（18:59 真机验证）

按用户要求交付"WiFi 能连、能出画面、光标正确渲染"的第一版。三处改动，全部真机验证通过。

### 9.1 持久化安装 id —— 零点击自动连的病根

`DeviceIdentity.get()` 原来每次冷启动 `generateRandomUUID`，服务名 `OpenDisplay-POC-<前8位>` 跟着变，新名字不在 OpenDisplay 的 `wifiRemembered` 里就不自动连。

改为对标上游 Android `DeviceIdentity.kt`：用 `@kit.ArkData` 的 `preferences.getPreferencesSync` 持久化 `installId`，首次生成后落盘，冷启动复用。`get()` 变成 `async get(context)`，两个调用点（MdnsProbe / Index.doStartSession）同步改。

**验证**：force-stop 重启 app 两次，mDNS 服务名始终是 `OpenDisplay-POC-0b9f3b39`（不再随机漂移）。把它加入 `wifiRemembered` 后重启 OpenDisplay，日志 18:45:58 零点击自动连：`connection ready → Connected → phone hello → cursor channel confirmed → stream selected HEVC 1024x2288@60fps → Extending to HarmonyOS`。全程无人工点击。

### 9.2 光标 sprite —— 协议链路

PROTOCOL.md 6.2：`cursorImg` 走 TCP，字段 `png`（base64 PNG，<24000B）、`nw/nh`（sprite 尺寸归一化到 display）、`ax/ay`（hotspot，sprite 内比例）。上游 `CursorView.kt`：`w=nw*视口宽, h=nh*视口高, left=px-ax*w, top=py-ay*h`。

- `ReceiverSession`：ControlMessage 补 `png/nw/nh/ax/ay`；`acceptSprite()` 用 `util.Base64Helper.decodeSync` 解码，回调 `CursorSpriteHandler`（原始 PNG bytes）。
- 位置不走 500ms 遥测轮询（光标会卡半秒），新增 `CursorHandler` 在 `acceptCursor` 里实时回调。
- `Index.decodeSprite()`：`image.createImageSource(ArrayBuffer).createPixelMap()`。**每次必须生成新 PixelMap 实例**——Image 只在 src 引用变化时刷新，改像素内容不触发。

**验证**（hilog `ODSprite`/`ODCursor`）：收到 `cursorImg #1: 13475 bytes nw1000=22 nh1000=14 ax100=18 ay100=13` → `PixelMap ready 280 x 400`；位置 `pos x1000=829 y1000=558 visible=1`。链路完整。

### 9.3 关键踩坑：XComponent surface 会盖住 Stack 兄弟组件

把光标 Image 放进 `Stack { XComponent; cursorOverlay() }`，数据全对、sprite 也解码成功了，但画面上**始终看不到光标**。逐层诊断：

1. 放大 sprite 到 40×56vp → 仍不可见；
2. builder 改成带参数形式（排除 @Builder 不刷新）→ 仍不可见；
3. 在 overlay 里放**无条件红色方块** → 红块立刻出现在 XComponent 左上角；
4. 在 overlay 里放**固定位置的真实 sprite** → 白色箭头光标出现了。

结论：**surface 类型的 XComponent 由独立 compositor 绘制，Stack 里的兄弟节点盖不住它**。正解是用 XComponent 的 `.overlay(builder)` 属性——它绘制在 surface 之上。搜索社区（`XComponent 全屏时 button 浮动到上面`）印证了同一结论。

最终实现：撤销 Stack，XComponent 直接 `.overlay(this.cursorOverlay(...))`，builder 按协议 nw/nh/ax/ay 定位。诊断代码（红块、固定 sprite、ODRender 日志）全部移除。

**验证截图**：`/tmp/od_diag3.jpeg` 显示壁纸画面上的白色箭头光标（诊断阶段固定位置）；最终协议定位版因本环境无辅助功能权限、无法把 Mac 鼠标移入扩展屏（v=0 隐藏），真实位置光标需用户手动把鼠标移到扩展屏确认。代码逻辑与上游 CursorView.kt 一致。

### 9.4 POC 预览窗的比例限制

POC 的 XComponent 是 210vp 高的横条，与 1024×2288 竖屏视频比例严重不符。纯协议值 `nh×210vp≈3vp` 会被压扁看不见，故加了 `max(..., 12vp)` 下限——真机全屏时协议值（约 28×40 物理像素）本就大于下限，不受影响。

### 9.5 构建与产物

```
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export PATH=/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH
hvigorw assembleHap --mode module -p product=default --no-daemon
```

产物 `entry-default-signed.hap` 10.4MB，`hdc install -r` 装机成功。编译零错误（仅 `getContext` deprecated 与 Base64Helper 抛异常的 WARN，无害）。

**遗留**：Mac 侧 hdc 传输分支（PR #129 模板）等上游 issue #148 表态；手写笔、后台长时保活未做。

## 十、产品界面：全屏 / 横屏 / 退出 / 会话切换（19:15 真机验证）

第九节之前那套是 POC 调试面板——所有指标堆在一页上。这一版改成真正的产品界面，对标上游 iOS 接收端。

### 10.1 两个状态，一套 code path

| 状态 | 界面 | 窗口 |
|---|---|---|
| idle | 深色底 + 双屏 logo + 状态胶囊 + 三条连接提示 + 上次连接 + 设置入口 | 状态栏可见、沉浸式背景延伸到底部手势条 |
| streaming | 视频铺满 + 光标 overlay + 左上半透明信息胶囊 + 右上 ✕ | `setWindowLayoutFullScreen(true)` + `setWindowSystemBarEnable([])`，状态栏导航栏全隐 |

判定：`session.connected && streamWidth > 0`（`streamWidth` 来自 `streamConfig`），250ms 轮询里检测跳变，切换状态并进出沉浸模式。

**XComponent 常驻且尺寸恒定**：`height('100%').aspectRatio(videoRatio())`，idle 时由不透明 idles 层盖住。这样 surface 从不重建，decoder 不用反复 init——第九节的分辨率切换问题在这版不再出现。

### 10.2 横屏与旋转

`aboutToAppear` 里 `setPreferredOrientation(AUTO_ROTATION)`。设备转成横屏后 `display.on('change')` 触发 `scheduleReHello()`，`hello` 上报新的 `panel`（实测 `panel 2848x1276 @2.975`），Mac 重建横屏虚拟屏 `HELLO → streamConfig HEVC 1152x516@60fps → Extending to HarmonyOS (1152×516)`，画面比例正好填满，无黑边。

idle 页因此要两种布局：竖屏单列居中，横屏左右两栏（横屏只有 ~430vp 高，单列会把按钮挤出屏幕）。判断用 `rootW > rootH`。

### 10.3 退出：必须发 `closing`

❌ 直接 `stop()` → Mac 认为线断了，几秒内重连，用户退不出去。
✅ 先 `{"type":"closing"}`（PROTOCOL.md 6.1）再断开：

```
[19:05:45.819] receiver app closed — ending session
[19:05:45.819] session closed by the receiver — ending
[19:05:46.434] WiFi discovery: no receivers found
```

Mac 端干净结束会话并停止重拨。此时设备同时 `mdns.unregister()`，从 Bonjour 列表消失；idle 页变成"已暂停"并给出"继续显示"按钮。点它重新 `register` + `start`，Mac 端重启 app 或重新选择设备即可零点击连回（实测 `19:09:59 Extending to HarmonyOS`）。

### 10.4 多屏与会话：协议层面的硬约束

查了 PROTOCOL.md 与上游源码，**没有"多显示器切换"这个概念**：

- `streamConfig` 只有 `codec/width/height/framesPerSecond`，没有 display 列表；
- Mac 端 `CGVirtualDisplay` 一次只建一块虚拟屏，尺寸由最近一次 `hello.panel` 决定；
- 协议明文：**"A receiver serves one sender at a time."** 新连接到达时在旧会话还活着的情况下接管、并在新来者首批字节到达后切换；旧会话被取消、decoder 重置、重发完整 `hello`。
- sender→receiver 的所有消息（`welcome`/`streamConfig`/`ping`/`cursor`…）**都不携带主机名或主机标识**，设备端只能从 TCP 对端拿到 IP。

所以设备端能做的"多屏"只有会话层面：记住最近连过的对端 IP（`preferences` 存 `recentHosts`，idle 页显示"上次连接 x.x.x.x"）、提供主动断开让位。真正的多显示器是 Mac 端的事（一台 Mac 连多台设备，每台各是一块屏）。

### 10.5 踩坑

| 现象 | 根因 | 解法 |
|---|---|---|
| 底部一条白条，和深色界面对不上 | 手势指示条区域在安全区外 | `.expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])` 让背景画到下面 |
| idle 内容贴顶不居中（连试 3 种写法） | `if` 分支节点、@Builder 嵌套都会让 `height('100%')` 以内容高度为基准 | 改成独立 `@Component`（`view/IdleView.ets`），横竖两套布局都用 `visibility` 切换、不用 `if` |
| 光标层挡住触摸 | overlay 里的 Image 参与命中测试 | overlay 根节点 `.hitTestBehavior(HitTestMode.Transparent)`（SDK 文档 20894 行明确写了） |
| 横屏时按钮被挤出屏幕 | 430vp 放不下单列 | 横屏两栏布局 |

### 10.6 文件

- `pages/Index.ets` — 状态机、窗口控制、会话生命周期、光标 overlay、streaming HUD、诊断面板
- `view/IdleView.ets` — idle 界面（竖屏单列 / 横屏两栏）
- `probe/ReceiverSession.ets` — 新增 `sendClosing()`

**产物**：`entry-default-signed.hap`，`hdc install -r` 装机，编译零错误。

**遗留**：手写笔（`pencil`/`proximity`）、USB hdc 传输分支（等 issue #148）、长时后台保活。

## 十一、图标、调试入口与光标流畅度（2026-12-08 19:40 真机验证）

### 11.1 官方图标

原先 `AppScope/resources/base/media/app_icon.png` 与 `entry/.../media/icon.png` 都是 DevEco 模板默认图标（725 KB 的那个蓝色占位）。上游仓库 `peetzweg/opendisplay`（`com.peetzweg.opensidecar.mac` 的同一个项目，Mac 应用 `/Applications/OpenDisplay.app` 即它发布）里 iOS 的 1024 图标就是品牌图标：

```
https://raw.githubusercontent.com/peetzweg/opendisplay/main/iOS/Assets.xcassets/AppIcon.appiconset/icon-1024.png
```

直接替换两个 `app_icon.png` / `icon.png`（1024×1024，边缘到边缘，两块带笑脸的屏幕：前蓝 `#0A84FF`、后浅蓝 `#7BDFF7`）。顺带把 `app_name` / `entryability_label` 从 `OpenDisplay POC` 改成 `OpenDisplay`——原名在桌面被截断成 "OpenDisplay ..."。

> 注：HarmonyOS 对**单层图标**会做一层遮罩并内缩，桌面看到的是白底 + 内缩的圆角方块，和官方 iOS 图标观感一致；如果要贴满整块，需要拆成 `foreground` + `background` 的 layered icon，而官方仓库只提供合成好的整图，没有前景层。

### 11.2 调试控制台入口

`设置与诊断` 页底部新增「调试」段 → 「调试控制台」（`view/DebugConsole.ets`），把之前 POC 阶段的探针能力全部接回来，且都作用在真实的对象上：

| 段 | 能力 |
|---|---|
| ① 能力与广播 | HEVC 解码器探测（启动时自动跑一次）、服务名、mDNS 状态、surface 就绪、重新注册 / 注销 |
| ② 本地回放 | 加载 rawfile 测试码流 → 拆 AU → 开始/停止回放；回放会先断会话接管 surface，用来把「画面不动」和「网络不通」分开 |
| ③ 会话动作 | 重发 hello、请求关键帧、发 closing、重启会话 |
| ④ 原始计数 | 帧数、光标消息/速率/最大间隔/序号/丢弃、sprite 数、解码推入/渲染/错误/平均 |

本地回放的原生调用顺序是 `init → loadStream → start`：`init()` 在 `codec_ != nullptr` 时直接返回（不重建），`loadStream()` 会清空 `pending_`，`start()` 从 `pending_` 取帧——先 load 后 init 会被清掉，先 start 后 load 会因队列空而空转。

### 11.3 光标不丝滑：四个真实原因

用户反馈「鼠标移入后移动不流畅，明显不如 iPhone/macOS 原生」。查下来不是网络，是渲染路径，四个问题都在日志/代码里对得上：

**① surface 节点每 250ms 被摘挂一次。** 真机 hilog：

```
RSNode::RemoveChild, SurfaceNode:[name: hevc_surfaceSurface]
RSNode::AddChild,    SurfaceNode:[name: hevc_surfaceSurface]
```

间隔精确 250ms，正好是 `statsTimer` 的轮询周期——页面级 `@State` 一变更，`build()` 重跑，`XComponent` 的 modifier 链被重新下发，渲染服务就把 surface 节点从树上摘下再挂回。一个反复离开渲染树的 surface 根本没法平稳出帧。改法：把 `XComponent` 拆进独立组件 `view/VideoLayer.ets`，`@Prop ratio` 只在 `streamConfig` 变分辨率时才变，页面 4Hz 的轮询再也不碰它。改完同样日志从「每 250ms 两条」降到「启动时两条」。

**② 每个光标采样都重跑整页 build。** Mac 端 `startCursorEcho` 是 8ms 定时器（120Hz）。旧实现把 `cursorX/cursorY/cursorVisible` 三个 `@State` 放在页面里，每个采样都让整页（XComponent + HUD + 两个面板）重跑一次 diff。改法：`view/CursorView.ets`，位置状态放进 `@Observed CursorTrack`，组件用 `@ObjectLink` 接——采样只更新绑定到该字段的那一个 `Image`，页面 build 不参与。

**③ `position()` 是布局属性，`translate()` 才是变换属性。** 旧代码用 `.position({x, y})`，每次采样要重新 measure/layout 一个 100%×100% 的 Stack；换成 `.translate()`，只做渲染期变换，不进入布局。隐藏也用 `.opacity(0)`，不用 `if (visible)` 销毁重建节点。

**④ 视频热路径每帧两次全量分配。** `onMessage()` 以前无条件把缓冲区和来包合并（`new Uint8Array(len)` + 两次 `set`）再 `slice`，60fps 下每秒 120 次全帧拷贝，GC 停顿会同时打到光标（同一 JS 线程）。改成「缓冲为空时直接以 `ArrayBuffer` 视图就地解析」——`new Uint8Array(buffer)` 是视图不是拷贝，只有半包才真正 `slice` 一次尾巴。顺带把 `new util.TextDecoder()`（每个 UDP 包一个）换成复用实例，并去掉每包一次的模板字符串。

**结论与判据**：现在 `ODCursor` 每 5s 打一行 `rate=/gapMax=/dropped=`，调试控制台也有同样的数。判读方式：

- 速率 ≥80/s 但看起来仍一顿一顿 → 瓶颈在本机渲染；
- 速率 <30/s 或 `gapMax` 远超 35ms → 瓶颈在 WiFi/UDP；
- `dropped` 持续增长 = 序号倒序（UDP 乱序），不是丢帧。

用 Python 模拟端（`/tmp/live_test.py`，8ms 间隔发 UDP 光标 + 60fps 推码流）实测：`rate=88~93/s gapMax=25~52ms dropped=0`——**这个速率上限是 Python 发送端自己的定时精度，不是接收端的**；Mac 的 `DispatchSourceTimer` 才是真正的 8ms。丢帧数 0 说明接收端一条没落。

### 11.4 又一个坑：@Builder 按值传参不刷新

诊断页一直显示「未广播 / 未监听」，而它背后的 idle 页明明已经显示了服务名。原因不是状态没变，而是：

```ts
@Builder DiagRow(label: string, value: string) { ... }
this.DiagRow('类型', this.mdnsState.serviceType)   // 按值传递 → 参数在首次构建时被快照，之后永不更新
```

ArkUI 的 `@Builder` 只有「按引用」调用（不带参数，或参数用 `$$`）才会跟随状态刷新。改法：抽成 `view/InfoRow.ets`（`@Prop label/value`）和 `view/ActionButton.ets`（回放按钮的文案要在「开始/停止」之间切换，同样不能用按值 @Builder）。这也是诊断页此前看起来「全是默认值」的真正原因。

### 11.5 文件

- `view/CursorView.ets` — `@Observed CursorTrack` + 光标图层（translate/opacity）
- `view/VideoLayer.ets` — 独立 XComponent 组件，把页面抖动挡在 surface 之外
- `view/DebugConsole.ets` — 调试控制台；`view/InfoRow.ets` / `view/ActionButton.ets`
- `probe/ReceiverSession.ets` — 光标速率/间隔/丢弃统计、复用解码器、`onMessage` 零拷贝快路径、`resendHello()`
- `pages/Index.ets` — 接入上述组件、诊断页「调试」入口、本地回放生命周期
- `AppScope/.../app_icon.png`、`entry/.../icon.png` — 官方 1024 图标

**真机验证**（4VF0225722012322，19:29–19:40）：图标已是官方双屏笑脸；诊断页数值实时刷新；调试控制台「HEVC 存在 / mDNS 广播中 / surface 就绪」；本地回放能出彩条测试图（`init → loadStream → start`，118 AU），停止后自动回到「等待电脑连接」；模拟发送端 1052×2288@60fps + 120Hz 光标时画面与光标箭头正常，surface 节点不再周期性摘挂。

### 11.6 应用内标识也用官方 AppLogo（2026-12-08 19:45）

上一轮只换了桌面图标，idle 页顶部的标识还是手绘的两个圆角矩形（灰 + 紫），跟品牌毫无关系。官方 iOS app 在里面用的是**另一份资源**：

```
iOS/Assets.xcassets/AppLogo.imageset/applogo.png    512×512 RGBA
OpenSidecarPhoneApp.swift:190   Image("AppLogo").resizable().scaledToFit().frame(width: 132)
```

这份 `applogo.png` 与 AppIcon 不是同一张：四角透明，中央是一块白色圆角底板，图案（后屏深蓝圆盘 + 前屏浅蓝圆盘、黑色描边、两只笑脸）画在底板上。已替换为 `entry/src/main/resources/base/media/app_logo.png`，`IdleView.Logo(size)` 改为 `Image($r('app.media.app_logo')).objectFit(ImageFit.Contain)`，竖屏 132、横屏 104（横屏只有 ~430vp 高，132 会把标题挤下去）。

同时把启动页对齐品牌：`module.json5` 的 `startWindowIcon` 从 `$media:icon` 改成 `$media:app_logo`（icon 是不透明白底方图，启动瞬间会闪一块白），`start_window_background` 从 `#FFFFFFFF` 改成 `#FF0A0A0D`——启动页、idle、全屏播放底色现在同一个黑。

> 注意：深色页面上能看见那块白色圆角底板，因为官方 logo 自带它（iOS 亮色模式下白底融入背景所以看不见）。要"纯图案无白底"必须重新出图：白色区域透明化后黑描边在黑背景上同样会消失，等于要改描边色，那就不是官方资产了。保持原样更忠实。

## 十二、接上真 Mac 后暴露的五个硬伤（2026-12-08 20:00 真机实测）

在此之前所有验证都用 `/tmp/live_test.py` 模拟发送端，尺寸是写死的 1052×2288 / 1152×2288。真 Mac 一接上，问题全出来了。

### 12.1 hello 把发送端锁死在错误的编码尺寸

```ts
videoCaps: [{ codec: 'hevc', maxWidth: 1152, maxHeight: 2288, maxFrameRate: 60 }]
```

这是模拟端遗留的硬编码。Mac 端日志：

```
stream selected: HEVC 1152x516 @60fps from 5696x2552 quality=best
```

一块 2848×1276 的屏只拿到 1152×516（**40%**）。改为上报面板物理尺寸后：

```
stream selected: HEVC 2848x1276 @60fps from 2848x1276 quality=best
```

1:1，不缩放。

### 12.2 hello.panel.pointsWide/High 传了物理像素

6.7 里 `pointsWide/High` 是"接收端自己正在跑的桌面尺寸"，手机没有这个设置，**必须省略**（both or neither）。旧代码把物理像素原样填进去，发送端把它当 points × 2：

```
virtual display 25 resized to 5696x2552pt @2x at (-2848,0)   ← 面板的 2 倍
```

虚拟屏是面板的 2 倍大 → 用户把窗口往那个方向拖、把 Dock 挪过去，坐标和尺寸全对不上。省略后：

```
virtual display 25 resized to 1424x638pt @2x at (-1424,0)    ← 正好 2848x1276
```

### 12.3 解码器按 1152×2288 配置，流的却是 1152×516

`decoder.init(surfaceId, 1152, 2288)` 同样是模拟端尺寸。原生日志：

```
{h.vdec}{Configure} height = 2288 | width = 1152
{OnOutputFormatChanged} display_height = 516 | display_width = 1152
```

codec 被配置成一个竖屏 2.2:1 的栅格，再被流重协商成横屏 —— 能出图，但状态不干净。现在 **init 推迟到首帧**（此时 streamConfig 已到），按真实尺寸建 codec；streamConfig 换了分辨率就 stop→reset→下一帧重建。

### 12.4 真正致命的那个：OnNeedInput 的 100ms 超时（画面冻结的根因）

```cpp
self->cv_.wait_for(lock, 100ms, [self]{ return !pending_.empty() || !running_; });
if (!running_ || self->pending_.empty()) return;   // ← 把 input buffer 空手归还
```

注释自己写着 "Never return an unconsumed input buffer: the codec would stop asking for input"，代码却在超时后就这么干了。**帧间隔 > 100ms 的流（也就是任何低于 10fps 的时刻）必然触发一次空手归还，此后 codec 再也不请求输入**，`pending_` 只进不出：

```
19:51:28  pushFrame ... pts=2   queued=2
19:51:38  pushFrame ... pts=99  queued=57     ← 每 100 帧涨 100
19:51:53  pushFrame ... pts=199 queued=157
```

队列涨到 1551 帧，画面停在最后一帧。**这就是"把窗口拖过去不显示、把 Dock 移过来不显示"的全部原因**：不是没收到，是解码器死了，光标又走独立 UDP 通道照常动，所以看起来"连接正常"。

改成无限等待（`cv_.wait`），并在 `stop()` / `reset()` 里 `notify_all()` 唤醒（否则拆会话时会持着 codec 的 input buffer 卡死）。修完：

```
20:01:07  pushFrame ... pts=599 queued=1
20:01:27  pushFrame ... pts=699 queued=1
20:01:39  pushFrame ... pts=799 queued=1
```

队列恒为 1，稳定消费。

### 12.5 双指滚动的像素换算用了测试码流尺寸

`scroll.dx/dy` 是视频像素（6.1/7），旧代码拿 `STREAM_WIDTH/HEIGHT`（1052×2288）换算，实际流是 2848×1276 → 滚动速度差 2 倍且方向分量错。改用实时 `streamWidth/Height`。

### 12.6 实测结论

修完接真 Mac（2848×1276 HEVC 60fps 流）：

- 画面对角线是实时的：把剪映专业版的窗口放在扩展屏上，窗口内容正常显示，菜单栏时钟在走
- **Dock 会跟着鼠标来到扩展屏底部并显示**（这是 macOS 行为，不是我们画的）
- 手机触摸点在菜单栏「文件」上，Mac 光标精确落在「文件」上并高亮 —— 输入映射是准的

### 12.7 右键：上游还没做

`PROTOCOL.md` 的接收端→发送端消息只有 `touch`（began/moved/ended/cancelled）、`scroll`、`pencil`、`proximity`。**没有右键，也没有按键**。Mac 端 `InputInjector.handleTouch` 只注入 `.leftMouseDown/.leftMouseDragged/.leftMouseUp`。

上游 issue **#5 "Right-click and multi-touch gestures"（open）** 写得明确：

> - Two-finger tap (or long-press) → right click
> - Pinch → zoom
> - Drag with momentum
> - Double-tap → double click timing tuned
>
> The control channel already carries normalized touch + scroll messages; **this adds new message types** and the corresponding CGEvent mappings on the Mac.

同一件事还有 **#216 "feat(mac,ios): right-click input, multi-click timing & InputInjector test suite"（open）**。也就是说 iOS 端现在也没有右键 —— 不是鸿蒙端漏了。

我们能做的：在收到 `pv >= 4`（或对方明确支持）之前不发明私有消息；等上游合并后，接收端加 `twoFingerTap → rightButton` 的映射即可。

## 十三、画面"点了没反应"的真相：ScreenCaptureKit 是变化驱动的（2026-12-08 20:20 实测）

用户报三个现象：左下角有个方块点不动拖不动、剪映窗口左上角三个红绿灯点了没反应且 hover 无变化、右上角 ✕ 不需要。

### 13.1 先把结论摆出来

**输入链路完全正常，问题在回来的方向。** 实测证据：

| 动作 | 结果 |
|---|---|
| 手机点 Dock 图标 | Mac 菜单栏从 `OpenDisplay` 变成 `剪映专业版` —— 点击生效 |
| 手机点桌面空白 | 收到一个 **52 KB** 的大帧（整屏重绘） |
| 手机点剪映右上角按钮 | 光标精确落在按钮上（截图可见箭头就在按钮旁） |

**但画面在内容静止时几乎不出帧**：

```
20:05:47  pts=1299
20:06:01  pts=1699   (+14s)
20:06:56  pts=1799   (+55s)
20:08:16  pts=1899   (+80s)     ← 146 秒 5 帧
```

两张截图间隔 4 秒比对：3 634 048 个像素里只有 **27 个**变化。

根因在 Mac 端 `MacSender.swift` 的注释里写着：

```swift
// ScreenCaptureKit emits frames only when content changes.
```

SCK 是变化驱动的，虚拟屏静止时它就"没有帧可发"。光标走独立 UDP 通道，所以**光标照常动、画面是冻的** —— 这正是"点了没反应、hover 没变化"的全部来源。

### 13.2 红绿灯为什么永远不亮

截图放大剪映窗口左上角：三个圆点是**灰色**的。macOS 的窗口控制按钮在窗口非激活时就是灰的，鼠标悬停才着色并显示 × / − / +。

hover 确实让 macOS 重绘了，但那一帧**能不能到手机上**取决于 SCK 什么时候愿意合成。用户把鼠标移过去、看到还是三个灰点、以为坏了 —— 实际上 hover 已经生效，只是画面没刷新。

### 13.3 左下角那个方块

放大 2 倍看清了：**两个 App 图标（「剪映」+「剪映专业版」）浮在一块毛玻璃面板上，面板透出壁纸左下角的浅蓝云层**，左侧还被屏幕边缘裁掉一部分（能看到半个"速"字）。

判定：
- 不是我们画的任何东西（镜像里没有这层 UI）
- 不是 Dock 的**悬停**放大 —— `defaults read com.apple.dock magnification` = `0`，放大是关的
- 把光标用 `CGWarpMouseCursorPosition` 移到主屏中央，它**没有收起** → 不是悬停展开的 Stack，而是**点击打开后一直留着的面板**（Dock 的文件夹堆栈，或某个 App 贴着屏幕左下角的面板）

所以"点不动拖不动"是同一件事：那是画面里的一层旧像素，鼠标早已不在那儿，点它当然没反应。**在 Mac 上点一下桌面空白就会收起。**

### 13.4 试过但无效的两条路

**① 官方 escape hatch：让系统光标进画面**（`defaults write com.peetzweg.opensidecar.mac localCursor -bool false`，源码 229 行）

`config.showsCursor = !localCursor` —— 关掉自绘光标，让系统光标烧进捕获内容，理论上"光标一动就有帧"。实测：

```
8 秒内 post 423 次 mouseMoved 事件 → 只出 4 帧（≈0.5 fps）
```

结论：光标进画面也救不了，反而会让光标跟着 0.5fps 的画面走，比自绘更卡。**已还原 `localCursor=true`。**

**② 用 `kf` 逼帧**：Mac 端 `case "kf"` 只是"下一帧强制 IDR"，没有下一帧就没有下一帧。无效。

### 13.5 本端能做的两件事

**移除右上角 ✕**。iOS 接收端全屏页本来就没有退出按钮（`OpenSidecarPhoneApp.swift` 里的 `Close` 只关设置 sheet），它是纯全屏 surface，靠系统手势离开。鸿蒙端照做：`StreamingHud` 现在只有左上角一个会淡到 18% 的信息胶囊。另外那个 ✕ 正好压在 Mac 窗口自己的控制按钮上，会吞掉发给 Mac 的点击 —— 这也是它该消失的理由。

**加点击涟漪**。既然画面最多延迟一两秒，用户点完得不到任何回应就会反复点。`CursorTrack` 加 `rippleX/Y/Scale/Opacity`，`handleTouch` 的 `Down` 分支调 `pulseTouch()`：一圈细白环 340ms 内从 0.45 倍扩到 1.6 倍并淡出。纯本地渲染，不经过网络，点击立刻有回应。

### 13.6 还给上游的一个问题

`receiver app` 被强杀时会撤销 mDNS 服务，Mac 端日志：

```
service withdrawn and connection down — receiver app is gone, ending session
device disconnected — session wifi:OpenDisplay-POC-0b9f3b39 stopped
```

之后即使重新发现广播（`WiFi discovery: found ...`），**它不再自动重连**，必须重启 Mac 端应用。而"连接中断重试"路径（`Connection lost — retrying for 10s…`）是能自动恢复的。两条路径行为不一致，值得报给上游。

## 十四、菜单"弹出就消失"：点击的落点是按下处，不是抬手处（2026-12-08 20:35）

用户报两个新现象：

- Dock 图标上"右键"（触摸屏上实际是长按）弹出菜单，往「退出」移动时菜单就没了
- 点左上角苹果菜单、以及旁边 app 的菜单，菜单闪一下就消失

### 14.1 先把 Mac 的注入路径测干净

写了三个探针（`/tmp/menutest.swift`、`menuhold.swift`、`mh5.swift`），用 `CGEventPost` 复刻 `InputInjector` 的行为，再用 `CGWindowListCopyWindowInfo` 里 `layer == 101` 的窗口判断菜单还在不在：

| 注入序列（苹果菜单上） | up 之后菜单窗口 |
|---|---|
| down → 100ms → up | 在 |
| down → 8ms → up | 在 |
| down → 0ms → up | 在 |
| down → 按住 400ms → 菜单内拖动 | 一直在 |
| down → 按住 → 拖到菜单外 → up | 消失 |

结论：**注入路径本身没问题**。同一坐标 down+up，间隔 0ms 也能把菜单留住，menu tracking 在合成事件下是活的。所以"菜单消失"不在 Mac 端，是我们发过去的 up 落点不对。

（第一个实验还踩了坑：只看 `layer >= 100`，结果被之前打开的苹果菜单骗了——那个窗口的 owner 名会显示成当前前台 app（微信 / WorkBuddy），bounds 恒为 `(5,31 241x305)`。所有实验改成"先点桌面空白清场、再取基线"才有意义。）

### 14.2 根因：up 用的是手指抬起的位置

旧的 `handleTouch` 每个事件都发当下坐标：Down 发 `began(落点)`，Up 发 `ended(抬点)`。手指按在菜单栏上抬起时会往下一滑（接触面积变小，质心位移），几个 vp 就跨出 24pt 高的菜单栏。menu tracking 把这次 release 判成"点在菜单外"，于是菜单开完立刻关。

`InputInjector.handleTouch` 里 up 就是一条 `leftMouseUp`，没有落点修正（Mac 端也不该替我们猜），所以这锅在接收端。

### 14.3 换成上游 iOS/Android 那套按压状态机

对齐 `Android/.../protocol/TouchGestures.kt`（#188 的产物），重写 `Index.handleTouch`：

- **Down 不立即发 `began`**：记锚点 + 120ms 定时器，本地涟漪照旧立刻给反馈
- **Move 在 slop（8vp）内只发 `moved`**：Mac 上这是 `mouseMoved`，光标跟随、按钮不按下；超过 slop 才补发 `began` 并转 drag
- **Up：没拖动过的按压，down 和 up 都用锚点坐标**——点击落点由按下位置决定，抬手漂移不再影响
- **双指落下先撤回已发的 `began`**（发 `cancelled`，`clickState=0`），两指滚动不再误点第一指下面的东西
- 定时器在 Up/Cancel/双指/页面销毁四条路径上都清

```ts
private static readonly TAP_HOLD_MS: number = 120;
private static readonly TAP_SLOP_VP: number = 8;

// Up：按下后没走过 slop，就按按下点收尾
this.session.sendTouch('ended',
  this.touchDragged ? nx : this.touchAnchorX / this.viewW,
  this.touchDragged ? ny : this.touchAnchorY / this.viewH);
```

这一步同时修掉了两个副作用：双指滚动会先在落点处点一下（上游 #188 的问题，我们也一直有）；按住不动时手指的微抖会变成 `leftMouseDragged`，把菜单/拖拽判错。

### 14.4 右键：仍然要等上游

触摸屏上"右键"实际走的是长按，Mac 收到的是 `leftMouseDown` 按住不放，Dock 弹的是 **press-and-hold 菜单**，不是真 context menu。`PROTOCOL.md` 的接收端→发送端消息至今只有 `touch` / `scroll` / `pencil` / `proximity`，没有右键也没有按键位；上游 #5、#216 仍 open。

现在能用的路径是：长按 Dock 图标（不动）→ 菜单弹出 → **手指不松**移到菜单项 → 松手。松手位置在菜单外，菜单会关——这也是合成事件和真鼠标唯一还对不上的地方。

### 14.5 修完 14.4，轮到"点击不生效"：第二根手指把点击吞了（20:55）

用户反馈：菜单不再偷偷消失了，但**很多菜单点击不响应**。

先把"Mac 端到底能不能点中菜单项"这件事查实。用辅助功能 API（`AXIsProcessTrusted = true`）拿苹果菜单的真实结构：

```
barItem 'Apple' at (-1414,0) 34x30
item '关于本机'          at (-1419,36) 241x24
item '系统设置…，1项更新' at (-1419,71) 241x24
```

（菜单栏在虚拟屏上，x 从 -1414 起；每行 24 pt、分隔线 11 pt。之前按主屏坐标 (65,70) 盲点，正好点在分隔线上，难怪四个变体全 MISS。）

用 AX 给出的项中心 `(-1298.5, 83)` 注入 down+up：**系统设置确实启动了**。所以 Mac 端能点中菜单项，问题在接收端发出去的序列。

找到了，是我 14.3 引入的回归：

```ts
if (event.touches.length >= 2) { this.abortTouch(...); return; }   // ← 不区分事件类型
```

平板是手托着的，屏幕上经常还有第二个触点（手掌、另一只手的拇指）。**Up 到达时 `event.touches` 里仍然有两根手指**，于是这次抬手被当成"这是滚动"，`abortTouch` 直接把整个点击丢掉——一次都没发出去。

三处修正：

1. 双指判定只在 `Move` 上成立（真滚动必须移动），`Down`/`Up` 不再因为第二触点而丢弃
2. `Up`/`Cancel` 从 `changedTouches` 取"刚抬起的那根手指"，而不是 `touches[0]`（那可能是手掌）
3. 收尾距离从 8 vp 放宽到 `TAP_SETTLE_VP = 24`：菜单行只有 24 pt 高，指尖抬起时走十几 vp 很常见，按 8 vp 判"拖动"会让 up 落在下一行甚至菜单外

另外给按压加了 `touchId`，`Move` 用 id 找主指，别的手指乱动不会把光标带跑。

## 十五、点击落在「上一个光标位置」：合成鼠标需要一拍稳定时间（2026-12-08 21:05）

用户报三件事：

- 点微信窗口左下角的设置，弹出来的却是顶部菜单栏里「微信」的菜单，错位很严重
- 那个菜单**关都关不掉**，一直挡在窗口上
- 某个窗口移进去之后就「被锁定」了，长按也拖不动

### 15.1 先证明菜单是真的、不是残影

`CGWindowListCopyWindowInfo` 里筛 `layer == 101`：帧 `(-1386,31 177x270)`、`alpha=1.0`、`onScreen=true`——和用户截图里那个 About/Hide/Quit 菜单完全对得上。苹果菜单项的 AX 帧是 `(-1414,0 34x30)`，下拉菜单从 `y=31` 起算，所以**菜单栏只有 30 pt 高**，`y=58` 的点击不可能落在菜单栏上。也就是说：我们发过去的那个 down，被系统当成了菜单栏点击。

### 15.2 复现出来的两个「0 毫秒」问题

用 `CGEventPost` 复刻 `InputInjector` 的行为，在同一坐标上反复试（/tmp/mxh.swift、mxi.swift）：

| 序列（点窗口中间） | 结果 |
|---|---|
| moved → down → up（都 0 ms） | 4 次里 1 次冒出微信菜单 |
| moved → 50 ms → down → 50 ms → up | 4 次 0 次 |

同理，`moved` 和 `down` 之间没有间隔时，down 是按**上一个光标位置**路由的（窗口服务器用的 `windowUnderCursor` 缓存要等 move 被处理完才刷新）。这解释了两件看似无关的事：

- 点微信设置却弹出顶部菜单——落点被路由到了「光标上一次待的地方」
- 「窗口被锁定、拖不动」——按下和抬起挤在同一瞬间，有时候按下丢了、有时候抬起丢了，Mac 那边的左键状态就和手指对不上

### 15.3 改成「按下即按下、抬起才抬起」

`Index.handleTouch` 重写：

- **Down**：立刻发 `moved`（把指针挪到手指落点），50 ms 后发 `began`
- **Move**：一路发 `moved`；走过 8 vp 的 slop 立即补 `began` 转拖拽（拖窗口不能等这 50 ms）
- **Up**：发 `ended`，落点用按下点（`TAP_SETTLE_VP = 24`，菜单行只有 24 pt 高）；若这次按压短于 50 ms，先补 `began`，50 ms 后再 `ended`
- 双指只做滚动，并先把第一指按下的键撤回（`cancelled`，`clickState=0`）
- 坐标只取 `event.touches`：这套 ArkUI 上 `changedTouches` 的 x/y 会给 0，归一化后就是屏幕左上角——又是菜单栏

### 15.4 顺带修掉的「抬手永远发不出去」

`event.touches` 在 Up 事件里**仍然包含正在抬起的那根手指**，所以按「id 还在 touches 里 = 没抬」判断，`ended` 一条都发不出去。表现出来就是每次新按下都会打印 `down while pressed — closing the previous press`，然后补一个 `cancelled`。`cancelled` 在 Mac 上是 `leftMouseUp` + `clickState=0`：**会松开按键但不构成点击**。于是菜单看着被关掉了，可任何按钮都点不中——正是用户说的「点了不生效」。

现在用 `changedTouches` 判断是哪根手指离开，`all.length <= 1` 兜底。

### 15.5 还剩什么

- 偶尔仍会打开那个 app 菜单（同点连点里约 1/4）。一旦打开，**平板上的点击关不掉它**：它没有进入 menu tracking，是个「僵尸菜单」，只有让微信失活（点桌面/点别的 app）才会被销毁。
- 键盘仍然没有通道：`PROTOCOL.md` 的接收端→发送端只有 `touch`/`scroll`/`pencil`/`proximity`，上游 #5、#216 还开着。
- 诊断日志踩坑：`hilog` 不支持 `%{public}f`，会原样打成 `}f`；数字要先 `toFixed()` 再按 `%{public}s` 输出。

---

## 十六、完整复刻核查：把上游整个仓库拉下来逐文件对照（2026-12-09 09:40）

### 16.0 术语约定

后续沟通里的「**当前屏幕 / 当前窗口**」一律指**我们 app 制造的虚拟显示器及其中的窗口**，不是默认连接的其他物理显示器。之前几节的「回到正确的窗口」「移入窗口」都按这个口径读。

### 16.1 先给结论

**没有完整复刻，也不是「读完了原本代码再改写」。** 三点，逐条有据：

1. 工程里只有 `harmony/` 一个源码目录，26 个文件 / 2802 行 ArkTS，**没有 iOS / Android / Mac 源码，也不是 git 仓库**。README 第 3 行从第一天就写着「仍不铺完整业务代码，只做协议链路验证」——定位是 POC，不是复刻。
2. 之前是**按需点读**：卡到哪查哪。实际读过的只有 8.4 的 `Mac/Usbmux.swift`(306) / `Mac/USBAccessory.swift`(605) / `AccessoryLink.kt`、9.1 的 `DeviceIdentity.kt`、9.2 的 `CursorView.kt`、10.4 的 PROTOCOL.md 会话约束、11 的两个 iOS 图标资源、13.5 的 `OpenSidecarPhoneApp.swift` Close 按钮、14.3 的 `TouchGestures.kt`。**整个仓库今天第一次完整拉下来**：`codeload.github.com/peetzweg/opendisplay/tar.gz/refs/heads/main`（在 `/tmp/od_upstream/repo`，610 个文件，不进工程）。
3. 「原本 app 本身的设置内容一个都没有」——**属实**。我们的「设置与诊断」页（`Index.ets:925-1053`）全是只读 `InfoRow` + 两个操作按钮 + 调试控制台入口，**零个设置项**，本质是诊断面板。

架构口径也要说清：用户连的是官方发行版 `/Applications/OpenDisplay.app`（`com.peetzweg.opensidecar.mac` v1.31.0），**我们只写鸿蒙接收端**。Mac 侧的 `InputInjector` / `DisplayArrangement` / `OriginRestore` 是官方 app 自带的、正在跑的代码，其源码在上游仓库里可读。所以下面所有「输入语义」问题都落在**我们发出去的序列**上，不是 Mac 端缺能力。

### 16.2 规模与覆盖对照

| 维度 | 上游（iOS + Android + Mac + Shared） | 我们的鸿蒙端 | 结论 |
|---|---|---|---|
| 文件总数 | 610（Android 33 / Mac 20 / MacTests 19 / iOS 7 / Shared 7 …） | 26 | — |
| 接收端核心 | iOS `OpenSidecarPhoneApp.swift` 1339 行；Android 33 个 kt（含 5 个单测） | `Index.ets` 1149 + `ReceiverSession.ets` 806 + 10 个 view/probe | 量级不同，且无测试 |
| 单点测试 | `TouchGesturesTest.kt` / `ProtocolTest.kt` / `PenInputTest.kt` 等 5 个 | 0 | 状态机改动没有回归网 |
| 设置页 | iOS `SettingsView`(334-465) + Android `SettingsDialog.kt` + `AppPrefs.kt` | 「设置与诊断」只读诊断页 | 0 项 |

### 16.3 协议消息对照（PROTOCOL.md 6.1 / 6.2）

| 方向 | 协议定义 | 我们已实现 | 缺口 |
|---|---|---|---|
| 接收→发送 | `hello` `ping` `touch` `scroll` `pencil` `proximity` `kf` `stats` `sleeping` `closing` | `hello` `ping` `touch` `scroll` `kf` `closing` | **`pencil` / `proximity` / `stats` / `sleeping`** |
| 发送→接收 | `pong` `ping` `cursor` `cursorImg` `welcome` `updateRequired` `streamConfig` `power` | `pong` `cursor` `cursorImg` `welcome` `updateRequired` `streamConfig` | **`power`**（6.6 关机动作） |
| 子能力 | 6.3 UDP 光标、6.4 `hello.addrs` 有线升级、6.5 `videoCaps`/legacy 解码上限、6.6 `hello.power`、6.7 `panel`、8.1 时钟同步、8.2 liveness、5.3 IDR 恢复 | 6.3 / 6.7 panel / 8.1 / `kf` 有 | 6.4、6.5 legacy ceiling、6.6、8.2 完整状态机 |
| 6.3 控制消息 | `cursorAck`（无其他字段）：UDP flow 首个被接受 datagram 的送达确认 | 已实现，UDP / TCP 两条路径都发 | **16.3 初版误判为「私造」，2026-12-09 已纠正** |

> **审计纠错（2026-12-09）**：16.3 初版只看 6.2 的消息表就断言 `cursorAck` 是我们私造的，**这是错的**。PROTOCOL.md 6.3 正文（第 490 行）明确写了 *"On the first accepted datagram of a flow the receiver sends `cursorAck` (a control message with no other fields) over TCP"*，上游 `Shared/StreamReceiver.swift:584`、`Mac/MacSender.swift:2539`、`Android/.../ReceiverServer.kt:369` 也都在发/收。它没出现在 6.2 表里是因为它是 6.3 的 UDP 通道控制消息。**该消息保留，P3 里「去掉 cursorAck」这一条撤销。** 教训：协议核对要连正文一起读，不能只看表格。

### 16.4 设置项对照（用户点名的那一条）

| 官方 iOS `@AppStorage` / Android `AppPrefs` | 我们 |
|---|---|
| `deviceName` / `serviceNameEditor`（可编辑，影响 mDNS 名与 `hello.device`） | 无（设备名写死） |
| `showAnalytics`（Performance overlay 开关） | 无（只有诊断页里的静态数字） |
| `metalRenderer`（iOS 实验渲染器开关） | 无（平台不适用，但应有对应档位） |
| `hasConnectedBefore` / `onboardingDismissed`（引导页状态） | 无引导页 |
| `rateAppTapped` / 评分入口 | 无 |
| 连接日志 `LogDialog` / `DiagnosticsLogView` | 有，但叫「调试控制台」，是 POC 探针不是日志查看器 |
| 本地网络权限引导、官网 / GitHub / Ko-fi / 版本号 Section("About") | 无 |

`AppPrefs.kt` 注释原文：*"The receiver's own settings; same keys and meaning as the iOS app's @AppStorage."* —— 两端设置项是**刻意对齐**的，我们两端都没对。

### 16.5 「拖入当前屏幕后 app 卡死」：逐行可证，不是玄学

上游 `Mac/InputInjector.swift` 自己把机制写在注释里了：

```
30-33:  // A real event source (vs nil) plus non-zero clickState on down/up: menu
        // tracking treats sourceless/zero-click synthetic clicks as malformed — menus
        // open but their tracking session breaks, leaving zombie menu windows
        // composited on the display (visible in the stream, unclickable).
96:     type = isDown ? .leftMouseDragged : .mouseMoved
98:     case "ended": guard isDown else { return }   // 没有 down 的 up 直接丢
101-105: case "cancelled": type = .leftMouseUp; isDown = false; clickState = 0
```

`InputInjector` **完全信任接收端的 down/up 严格配对**，自身没有超时、没有自愈。上游 `TouchGestures.kt:119-124` 的 `cancel()` 就是为此存在：`if (downSent) output.touch("cancelled", ...)`。

我们 `Index.ets` 有三处中断路径调了 `abortTouch(false)`——参数 `false` 就是**不发 `cancelled`**（`:693-702`）：

- `:156` `aboutToDisappear()` → `abortTouch(false)`
- `:707` `if (!this.streaming)` → `abortTouch(false)`（**断开当前屏幕 / 退出会话正是走这里**）
- `:748` 短按路径：`commitPress()` 已发 `began`，却先 `abortTouch(false)`，把 `ended` 挂到 50ms 后的 `releaseTimer`

再加上 `:741` 发完 `ended` 后 `abortTouch(false)` 会把本地 `touchDownSent` 清成 false，而**本地状态与 Mac 的 `isDown` 就此脱钩**：下一次 `:792` 的 `down while pressed` 保护看不到任何 pending，直接开新按压，Mac 的 `isDown` 从上一轮一直延续下来。

**根因链**：

```
鸿蒙端某条中断路径丢了 ended/cancelled
  → 官方 Mac app 的 InputInjector.isDown 永久 true
  → 后续所有 moved 被注入成 leftMouseDragged（而不是 mouseMoved）
     或菜单 tracking 被 zero-click 打断留下僵尸菜单窗口
  → AppKit 的 mouse/menu tracking loop 永不退出，目标 app 主线程阻塞
  → 断开只断 TCP，Mac 端注入器状态与 app 进程状态都不重置
  → 窗口被 OriginRestore 归位也没用，进程还是卡死 → 只能 kill
```

这五条观察全部对得上：**100% 复现**（拖入本身就是一次 down→N×dragged→up，up 一丢必残留）、**跨 app 无关**（卡的是 AppKit 事件循环，不是 app 逻辑）、**断开不恢复**（状态在 Mac 进程里）、**必须杀进程**（主线程阻塞）、**iPhone 官方接收端正常**（它的序列配对完整，`TouchGestures`/iOS VideoView 有完整 cancel 路径）。昨天 15.5 记的「1/4 概率僵尸菜单、平板关不掉」是同一个机制的早期症状，今天升级成了进程卡死。

**关键判断**：这不是调 `PRESS_DELAY_MS` 能修的，是「发送侧状态机的配对不变量没建立」。14.3 我们对齐了 `TouchGestures.kt` 的**正常路径**（锚点、slop、hold timer），但没对齐它的**异常路径**（`cancel()` / `pointerDown()` / `pointerUp()` 的三个补发 `cancelled`），还自己加了上游没有的 50ms 双延迟与「Down 先发 moved」。偏离参考实现之后又在上面打补丁，是这一轮反复的根子。

### 16.6 待办（按性价比；**2026-12-09 10:02 已全部落地，逐项核对见第十七节**）

1. **先止血**：把三处生命周期路径改成发 `cancelled` 释放 Mac `isDown`；短按的 `releaseTimer` 在被清理前必须补发 `ended`/`cancelled`。改动小但耦合 4 条路径，**需要真机逐场景回归**，不要在没设备时盲改。
2. **回到参考实现**：以 `TouchGestures.kt`（142 行，含 5 个单测）为准重建发送侧状态机，把 14.3 之后我们自己发明的 50ms 双延迟逐条对照、能删就删；先补 `TouchGesturesTest.kt` 等价的单测再改。
3. **补协议缺口**：`pencil` / `proximity` / `stats` / `sleeping` / `power`，以及去掉私造的 `cursorAck`。
4. **补设置页**：按 16.4 表逐项落，先做 `deviceName` + `showAnalytics` + 关于/日志，这三项是官方两端共有的最小集。
5. **仍等上游**：键盘 / 右键 / 双击（#5、#216 open）；静止画面不刷新（SCK 变化驱动）。这两类不是我们漏复刻，是协议与官方 Mac app 本身没有。

> 核查用的上游源码在 `/tmp/od_upstream/repo`（临时目录，重启会没）。若要把上游作为长期对照基线，建议在工程外单独 clone 一份并记 commit sha，不要塞进 `harmony/`。

---

## 十七、按优先级落地 + 代码审查（2026-12-09 10:02）

用户要求「按 16.6 的优先级做，完成后审查代码、核对各优先级的代码和功能，统一完成后再连手机测试」。**本轮没有连接真机**，只做静态验证。

### 17.1 验证结果

| 项 | 结果 |
|---|---|
| `tests/run.sh`（用 DevEco 自带 tsc 编译**生产用的同一份** `TouchGestures.ets` 后跑） | **12/12 PASS**，含 5 个上游等价用例 + 10 组「每条 `began` 必配 `ended`/`cancelled`」不变量 |
| `hvigorw assembleHap --mode module -p product=default --no-daemon` | **BUILD SUCCESSFUL**，0 ERROR |
| 产物 | `entry/build/default/outputs/default/entry-default-signed.hap`（10 MB，10:02） |
| 编译期间发现并修掉的问题 | 2 个 `arkts-no-untyped-obj-literals`（构造 `TouchGestures` 时传匿名对象）→ 改成 `SessionGestureOutput` / `TimerGestureScheduler` 两个 `implements` 的具体类 |
| 遗留 WARN | 均为既有技术债：`getContext` deprecated、`animateTo` deprecated、`Function may throw exceptions`（`display.getDefaultDisplaySync()` 等），不是本轮引入的错误 |

### 17.2 逐优先级核对表

| 优先级 | 落地位置 | 功能核对 | 验证方式 |
|---|---|---|---|
| **P1 生命周期止血** | `Index.ets:212/231/238/499/518/875/887` 共 **7 处** `gestures.cancel()`：页面销毁、页面隐藏、页面显示、会话停止、主动退出、断流、系统 Cancel | 每条异常路径都会补发 `cancelled`，Mac `InputInjector.isDown` 不再残留 | grep 逐条核对 + 单测 `cancel-after-commit` / `cancel-during-drag` / 不变量 |
| **P1 补 hidden gap** | `Index.ets:230 onPageHide` / `:237 onPageShow` / `:201 aboutToDisappear` | **原本 `onPageHide` 只在注释里写过、代码里根本不存在**。现在按协议分场景：隐藏发 `sleeping`（pv 2，唤醒后重连）、销毁发 `closing`（pv 2，彻底结束）；`closing` 后延时 120ms 再 `stop()`，避免帧没 flush 就被当成掉线 | 源码核对 PROTOCOL.md 6.1 |
| **P2 状态机重建** | 新增 `ets/protocol/TouchGestures.ets`；`Index.handleTouch` 只剩事件翻译 | 6 个输入方法 `down/pointerDown/pointerUp/move/up/cancel` + 3 个私有方法与上游 `TouchGestures.kt` **一一对应**；`holdDelayMs=120`、slop、centroid 滚动、natural sign 全对齐。**删掉自造的 50ms 双延迟和「Down 先发 moved」** | `tests/touch-gestures.test.cjs`：5 个上游用例逐字对齐期望值（含 `%.2f` 舍入差异修正）+ 7 个回归用例 |
| **P2 有意加固** | `TouchGestures.ets:70 down()` / `:89 pointerDown()` | 上游依赖 view 先调 `cancel()`；我们在 `down`/`pointerDown` 内部也补发 `cancelled`，因为漏一次的代价是 Mac 进程卡死而非多点一下 | 单测 `a new down while pressed retracts the old press` |
| **P3 协议补齐** | `ReceiverSession.ets` | 接收→发送补 `stats` / `sleeping` / `pencil` / `proximity`；发送→接收补 `ping`（8.2 health counters）处理；`power` 按 6.6 **显式忽略**（hello 从不上报该能力，HarmonyOS app 也无法关机） | 逐 type grep 对照 PROTOCOL.md 6.1/6.2；`hello` 不含 `power` 字段 |
| **P3 纠错** | `ReceiverSession.ets` `CursorAckMessage` 注释 | `cursorAck` **保留**（协议 6.3 定义），撤销 16.6 里「去掉它」的要求；补上出处 | PROTOCOL.md:490 + 三处上游源码 |
| **P3 诚实边界** | `sendPencil()` / `sendProximity()` | 只实现协议帧。SDK `ets/component/common.d.ts:9327` 的 ArkUI `TouchObject` 只有 `type/id/x/y`，**没有 pressure/azimuth/altitude/rotation**，组件层 `onTouch` 没有手写笔事件源。要接真笔需系统级 `multimodalInput` 事件或原生模块，**不伪造样本** | SDK 声明查证 |
| **P4 设置页** | 新增 `ets/probe/AppPrefs.ets`；`Index.ets` 设置区 `:1057`、关于区 `:1103`、叠层 `:1006` | 键名对齐官方 `AppPrefs.kt` / iOS `@AppStorage`：`deviceName` / `showAnalytics` / `hasConnectedBefore` / `onboardingDismissed` / `rateAppTapped`；设置页有 TextInput + Toggle + 版本 + 官网/GitHub/Ko-fi 链接 + 本地网络权限说明，原只读诊断项全部保留 | 源码核对 16.4 表 |
| **P4 设置真的生效** | `MdnsProbe.register(ctx, deviceName)` ×3、`ReceiverSession.setDeviceName()` → `hello.device`、`showAnalytics` → `PerfOverlay()`、`logFrameHealth` → `sendStats()` | 不是摆设：改名会 unregister→re-register 并 re-hello；叠层显示 sender `capFps`/`encDrops`/`netDrops`/`inp50·95`；`stats` 每 5s 发一次 | grep 调用链 |

**全局残留扫描**：旧状态机字段（`abortTouch` / `touchDownSent` / `PRESS_DELAY` / `RELEASE_DELAY` / `TAP_SETTLE` / `releaseTimer`）**全部清除**；源码里已无任何 50ms 时序 hack。

### 17.3 本轮新增/修改的文件

| 文件 | 动作 |
|---|---|
| `harmony/entry/src/main/ets/protocol/TouchGestures.ets` | **新增**，纯逻辑状态机（无 ArkUI 依赖，可被 tsc 编译测试） |
| `harmony/entry/src/main/ets/probe/AppPrefs.ets` | **新增**，设置持久化 |
| `harmony/entry/src/main/ets/pages/Index.ets` | 状态机委托、7 处生命周期出口、页面生命周期、设置页、性能叠层、stats 上报 |
| `harmony/entry/src/main/ets/probe/ReceiverSession.ets` | 协议消息补齐、sender health 字段、deviceName、power 忽略、cursorAck 注释纠错 |
| `harmony/entry/src/main/ets/probe/MdnsProbe.ets` | 服务名支持用户自定义 |
| `tests/run.sh` / `tests/touch-gestures.test.cjs` | **新增**，可离线跑的等价 + 回归单测 |
| `README.md` | 16.3 纠错、16.6 状态、第十七节 |

### 17.4 有意偏离上游 / 保守默认值（避免踩回去）

1. `down()` / `pointerDown()` 内部补发 `cancelled`：上游依赖 view 层，这里加固，理由见 17.2。
2. slop 用 **8 vp**（上游 10 px），单位是 vp 不是 px；`holdDelayMs` 保持上游的 **120**（不再是自造的 50）。
3. `deviceName` 默认**空字符串** = 不自定义，沿用装机 ID 派生的 `OpenDisplay-POC-xxxxxxxx` 服务名，**保持已验证过的零点击自动连**；只有用户显式改名才改变身份。
4. `hello` **不上报** `power`，收到 `power` 显式忽略（PROTOCOL.md 6.6 gate），因为 HarmonyOS app 无法执行关机且会话不走 host-to-host 直连线。

### 17.5 明确未做 / 必须真机验证（下次连手机时按此清单走）

- **本轮零真机操作**：没有 `hdc install`、没有 uinput 注入、没有点过菜单或拖过窗口。下列行为都只是静态验证通过：
  - 拖拽窗口进入当前屏幕后 app 是否还卡死（这是本轮的目标，必须真机复现）；
  - 断开当前屏幕 / 退出后 app 是否恢复；
  - `onPageHide → sleeping → 唤醒重连` 的完整时序（sender 是否按预期重拨、`streaming` 状态是否正确回落）；
  - 改名后 mDNS 重新广播 + re-hello 是否影响零点击自动连记忆；
  - 性能叠层的数值、`openUrl()` 的 `ACTION_VIEW_DATA` 跳转（本环境只查到 SDK 声明，没跑过）；
  - `TextInput` 在 Scroll 内的焦点/键盘行为（11.3 记录过 Scroll 内点击被 gesture judge 拒绝的坑，那里用 `Button` 才解决）。
- **仍等上游，不是本端漏复刻**：键盘通道、右键、双击（#5 / #216 open）；静止画面不刷新（SCK 变化驱动）；15.5 的「1/4 概率僵尸菜单」——本轮修的是「press 丢失导致进程卡死」，僵尸菜单本身是 zero-click / menu tracking 问题，仍需在真机上确认是否连带改善。
- **pencil 事件源缺失**（17.2）：协议帧已备好，但没有真实手写笔事件喂进去，不伪造。
- **早先 16.6 第 3 条写的「去掉私造 cursorAck」已作废**，不要照着改。

### 17.6 复现验证命令

```bash
# 1) 状态机单测（不需要 DevEco 工程、不需要设备、不需要网络）
cd <仓库根目录> && ./tests/run.sh

# 2) 完整 ArkTS 编译（产物 entry-default-signed.hap）
cd harmony
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home
export DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk
export PATH=/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin:$PATH
hvigorw assembleHap --mode module -p product=default --no-daemon
```

## 十八、官方功能点全集核查：键鼠归属、声音、以及「我们到底漏了什么」（2026-12-09 11:00）

用户质疑：「那肯定有键盘，不然我怎么输入，键盘鼠标，都要有，可能还有其他的你查一下官方代码，声音，视频播放什么的……纯靠触摸点击吗，效率也没有我的键盘鼠标高」。本轮把上游整个仓库（iOS / Shared / Mac / Android + PROTOCOL.md + README）按功能点重查一遍。结论分两层：**概念误解**和**真实缺口**必须分开，否则又会去改协议、改错层。

### 18.1 概念澄清：Mac 的键鼠本来就在 Mac 上，不经协议

`PROTOCOL.md` 6.7 原文：

> "The **sender decides the size of the extended desktop**: the user's keyboard and mouse are on the sender, so the user's choice lives there."

6.6 原文：

> "A receiver used only as a screen often has no keyboard or mouse, so the sender can ask it to power off."

官方定位是 **true display extension**（README Features 第一条）：虚拟显示器是 Mac 桌面的延伸，键盘 / 鼠标 / 触控板是 **Mac 本地设备**，由 macOS 原生路由到窗口，**完全不经过接收端 app、不经过 TCP 协议**。所以「协议里没有键盘消息」≠「不能用键盘」。用户上一轮确认自己用的是「Mac 的真实鼠标」，那条路径本来就是通的，我们的 app 不需要为它做任何事。

**若指的是「在鸿蒙设备端接蓝牙键盘 / 鼠标来操作 Mac」**（硬件键盘透传）：这是上游 Roadmap **#6 Hardware keyboard passthrough**，两端源码都没有，官方 iOS / Android 也没做。唯一例外是 iPad 外接指针：UIKit 把间接指针包成 `UITouch.type == .indirectPointer`，`VideoView.isFinger()`（`iOS/OpenSidecarPhoneApp.swift:1016`）接受它，于是**左键点击复用 `touch` 消息**到 Mac；但只有左键点击，没有右键、滚轮、修饰键、键盘按键。

反证也齐：`Mac/InputInjector.swift` 只有 `mouseButton: .left` + `scrollWheelEvent2` + tablet/proximity，全仓库没有 `CGEvent(keyboardEventSource:)` / `keyDown` / `keyUp` / `otherMouseDown` / `rightMouseDown`；`Android/.../MainActivity.kt` 没有 `onKeyDown` / `dispatchKeyEvent` / `KeyEvent`；`Android/.../Messages.kt` 与 `Shared/Protocol.swift` 的消息全集里没有 key / keyboard / audio / mouse。

### 18.2 官方功能点全集（按链路）

**显示链路（Mac → 屏）**

| 功能点 | 源码 / 依据 |
|---|---|
| 真扩展显示器（非镜像）+ 镜像模式 | `Mac/VirtualDisplay.swift`、`DesktopPolicy.swift`；README Features |
| USB 有线（usbmuxd，最低延迟） | `Usbmux.swift`、`USBAccessory.swift`、`AccessoryDeviceWatcher.swift` |
| WiFi Bonjour 零配置发现与零点击连接 | `Android/.../Advertiser.kt`、`ReceiverServer.kt` |
| Retina / HiDPI 面板像素级匹配 | `iOS/ReceiverPanelGeometry.swift`、`hello.panel`（6.7） |
| 横竖屏旋转 / 折叠 / 窗口 resize 重建 | `updatePanel()`、`ReceiverPanelGeometry` |
| H.264 / HEVC 硬件编码，no B-frames、低延迟码控 | `VideoEncoder.swift`、`StreamConfiguration.swift`、`hello.videoCaps`（6.5） |
| 帧丢弃背压 + 关键帧恢复 + 丢帧补发 | `MacSender.swift` `dropReplayTimer` / `refineTimer`、`kf` |
| 光标位置 UDP 快通道（120Hz，画面不含光标） | 6.3 `cursor` / `cursorImg` / `cursorAck`；`localCursor` 默认 true |
| 光标图片 sprite | `cursorImg.nw/nh/ax/ay/png` |
| 发送端健康遥测 | `ping.drops/encDrops/netDrops/pending/inp50/inp95/capFps` |
| 多设备各自独立扩展屏（#8 done）、一台 Mac 当显示器（#17 done） | README Roadmap Done |
| 从发送端关机（仅直连线、需 hello 声明） | 6.6 `power` |
| 画质档位建议（Default+Best / Fast / Larger Text） | FAQ |

**输入链路（接收端 → Mac）**

| 功能点 | 协议消息 | 源码 |
|---|---|---|
| 手指点击 / 拖拽 | `touch` began/moved/ended/cancelled | iOS `VideoView.touches*`；Android `TouchGestures.kt` |
| 双指滚动（视频像素、自然滚动方向） | `scroll` dx/dy | iOS `UIPanGestureRecognizer`；Android |
| Apple Pencil 压感 / 倾斜 / 方位 / 悬停 | `pencil` + `proximity`（pv3） | iOS `InputCaptureEngine`；Android `PenInput.kt` |
| iPad 外接指针左键点击 | 复用 `touch`（`.indirectPointer`） | iOS:1016 `isFinger()` |
| 接收端状态 / 时钟 / 关键帧 / 遥测 | `hello`/`ping`/`kf`/`stats`/`sleeping`/`closing` | 6.1 |
| 光标 overlay 本地实时渲染 | `cursor` 位置 + `cursorImg` | iOS `cursorLayer`（120Hz、`actions` 全 `NSNull()`）；Android `CursorView.kt` |

**官方明确未完成 / 不在范围**

- Roadmap（未完成）：#4 Apple Pencil（**代码其实已实现** pencil/proximity，README 滞后）、#5 右键与多指手势、#6 硬件键盘透传、#7 屏幕修饰键侧栏、#9 分辨率/画质设置、#10 HEVC（**代码已实现**）、#11 菜单栏 app 模式、#12 音频转发、#13 电池与生命周期感知、#14 远程访问、#16 加密 WiFi；#147「接收端 Mac 的键鼠回传给发送端」。
- 声音：FAQ `:283` 原文 **"Audio? Out of scope for now."**，对比表 `Audio | ❌`，全仓库 `iOS/Shared/Mac/Android` 无任何音频代码。**官方没有声音转发**。
- 「视频播放」不是独立功能：官方把 Mac 屏幕编码成 H.264/HEVC 流推给接收端解码呈现，播放能力即显示链路；FAQ 的 "Video and fast animation: Default + Fast" 只是画质档位建议。

### 18.3 我们鸿蒙端对照（26 文件 / 2802 行 ArkTS）

- **已有**：`hello`（panel/videoCaps/deviceName）、`touch`（P2 状态机对齐 `TouchGestures.kt`）、`scroll`、`pencil`/`proximity` 协议帧、`stats`/`sleeping`/`closing`/`kf`/`ping`/`cursorAck`、`cursor`/`cursorImg` 本地光标 overlay、HEVC native AVCodec 解码、时钟同步、设置最小集、性能叠层、生命周期 `cancelled` 配对。
- **本工程内可补（真实缺口）**：`.onMouse`/`.onHover`（等价 iPad 间接指针，当前只绑 `.onTouch`）、Pencil 事件源（SDK `TouchObject` 无 pressure/tilt，见 17.3）、画质/分辨率设置、引导页、日志查看器、USB 有线、镜像/多设备、Mac 当显示器、以及 18.4 的延迟诊断量。
- **要改协议 + Mac 侧注入器、且官方自己没做**：键盘透传、右键/中键/多指手势、修饰键、音频转发。这类**不建议自己先造**，先与上游确认（#5/#6/#12）。
- **当前手感主因（与输入功能点无关）**：画面端到端延迟。native `OnNeedInput` 在 codec IPC 回调线程 `cv_.wait()`，日志 `33-3.txt` 里慢回调累计占会话 73%；协议帧头 `cap`/`snd` 被 `stripTelemetry()` 整段丢弃，无法分段定位。见 10:55 工作日志。

### 18.4 结论

用户「没有完整复刻」的批评**仍成立**，但缺口要分三类，不能混为一谈：

1. **概念误解**：Mac 本地键盘 / 鼠标 / 触控板本来就不需要 app 转发，一直可用。
2. **本工程内可补**：设置、引导、日志、USB、`.onMouse`、画质设置、延迟诊断量等——这些才是我们真正欠的。
3. **上游官方自己没做**：硬件键盘透传、右键/多指、音频转发、修饰键——要动协议与 Mac 注入器，且需先与上游确认，不是「漏复刻」。

下一步仍建议先做 18.3 的延迟诊断量（纯增量、可离线编译验证），再补 `.onMouse` 等本工程内功能点；键盘 / 音频另立议题。

## 十九、延迟与精准度：先量化、再消阻塞（2026-12-09 11:25）

用户：「先解决延迟的问题，现在也能输入，鼠标也能操作，延迟和精准度不够」。键鼠是通的（Mac 本地原生，见 18.1），剩下两件事。本轮**未连真机**，只做离线可验证的改动 + 单测 + 完整编译。

### 19.1 为什么必须先测量

前几轮反复的根子是没有端到端延迟分段数据，只能靠现象猜时序，两次归因都错（12-09 10:30 的「双通道天生不同步」、11:00 之前的「协议没键盘」）。`PROTOCOL.md` 5.1 帧头自带 `{"cap":<捕获ms>,"snd":<发送ms>}`，配合 ping/pong 算出的 `clockOffsetMs`（8.1）可以精确分段，但 `ReceiverSession.stripTelemetry()` 一直把这段 JSON **整段丢掉**。这轮先补上，再谈优化。

### 19.2 三件改动

| # | 改动 | 位置 | 解决什么 |
|---|---|---|---|
| 1 | 新增纯逻辑 `FrameTelemetry.ets`：`findStartCode` / `parseTelemetry` / `stripFrame` / `computeLag`（enc、net、capAge 三段）/ `smooth`；接收侧解析帧头、记录 `lastCapMs`，UI 显示「画面年龄」 | `ets/protocol/FrameTelemetry.ets`、`ReceiverSession.ets:897`、`Index.ets:295` | 让延迟**可见且可分段**，不再靠猜 |
| 2 | native 异步喂帧：`OnNeedInput` 不再 `cv_.wait()` 等下一帧，而是把空闲 input buffer 存入 `freeInputs_` 后立即返回；`pushFrame()` 到来时主动 `PushOne()` 填充并 `PushInputBuffer`。`std::mutex` → `std::recursive_mutex`，所有 codec API 调用（含 `RenderOutputBuffer`）与 `reset()` 同锁，防重入与 UAF | `cpp/hevc_decoder.cpp/.h`、`napi_decoder.cpp`、`DecoderBridge.ets` | 消除日志里 `IStandardCodecListener code:2 cost` 共 263 条 / 累计 242s（占会话 73%）的回调阻塞；新增 `avgCallbackMs` / `avgFeedLagMs` / `avgRenderMs` 三个可验证指标 |
| 3 | `refreshStats` 轮询 250ms → 500ms；叠层加 3 行延迟数值；诊断页新增「延迟分段」与「几何 / 精准度」两节（流尺寸 / XComponent box / ratio / sprite 热点 / 时钟偏移） | `Index.ets:512, 1041, 1191` | 减少整页 @State 重建与 120Hz 光标 UDP 回调抢 JS 线程；给「精准度」一个可复核的几何量 |

**精准度结论**：核查 `VideoLayer.ets`（`.aspectRatio(ratio)` + `onAreaChange` 得到 `boxW/boxH`）、`CursorView.ets`（`translate(x*viewW-ox, y*viewH-oy)`）、`Index.applyCursorMetrics()`（`ox=spriteAx*w`）后，**没发现 letterbox 或热点偏移导致的系统性几何错位**。当前「点不准」仍指向 10:30 记录的画面过期（按旧帧判位），几何量只是留作真机复核。没改坐标逻辑，避免在没证据时再调时序。

### 19.3 真机怎么判定（叠层 / 诊断页读什么）

| 看哪个数 | 含义 | 判定与下一步 |
|---|---|---|
| **画面年龄** | `Date.now() - (lastCapMs + clockOffsetMs)`，此刻屏幕内容有多旧 | 几百 ms 以上就说明菜单高亮跟着旧帧走，是「错位/悬浮菜单跟不上」的直接解释 |
| cap→到达 / 编码 / 网络 | 采集→本端收帧拆解（Mac 侧 encode、单程 net） | 若大头在 **编码/网络**，接收端改不动，要查 Mac 出帧节奏（SCK 变化驱动，`MacSender.swift` 的 `dropReplayTimer` / `refineTimer`）或帧率协商 |
| 喂帧 / 渲染 / codec 回调 | 本端到达→PushInputBuffer、RenderOutputBuffer 耗时、回调阻塞 | 改动 ② 生效的标志是 **codec 回调 avg/max 从 ~900ms 降到接近 0**；若仍大，说明阻塞在输出侧或 surface，继续往那查 |
| stamp 帧 / 视频帧 | 有多少帧带 telemetry | 为 0 说明该版本 Mac 没打帧头，cap→到达不可用，只能靠画面年龄与三段本地指标 |
| 流 / 显示框、比例、sprite 热点 | 几何量 | 两个比例不一致 = letterbox 错位；热点明显偏离 = 光标图层偏移 |

按 `README 17.5` 的顺序连接手机复现「拖入当前屏幕」场景，然后读叠层。数值发回来，就能定向修真正的那一段。

### 19.4 风险与回退（必须真机验证）

- **唯一未验证的结构改动**：跨回调持有 `OH_AVBuffer`（`freeInputs_`）直到 `PushInputBuffer`。AVCodec / MediaCodec 语义下 input buffer 归 client 持有，回调返回后仍有效；但若该鸿蒙版本在回调返回即回收 buffer，会出现花屏或崩溃。诊断页 `codec 回调` 与 `推入/渲染` 可辅助判断。
- 离线验证已做：`tests/run.sh` **25/25 PASS**（状态机 12 + 遥测 13）、`hvigorw assembleHap` **BUILD SUCCESSFUL / 0 ERROR**，`BuildNativeWithNinja` 重编 799ms，HAP 内 `libopendisplay_native.so` 含 `free=%{public}zu` 与 `avgCallbackMs` 新字符串，确认 native 改动真的进了产物。
- 回退：native 三文件已备份在 `/tmp/hevc_decoder.cpp.bak-111645`、`/tmp/hevc_decoder.h.bak-111645`、`/tmp/napi_decoder.cpp.bak-111645`（项目不是 git 仓库，靠文件备份）。若真机异常，恢复这三个文件并把 `DecoderBridge.ets` / `Index.ets` 的四个新统计字段去掉即可，诊断量（改动 ①③）不受影响。

### 19.5 诚实边界

本轮**没有证明延迟已解决**：只消除了一个明确的反模式并给了测量手段。若真机显示大头在 Mac 出帧节奏（变化驱动、静止不补帧），接收侧改动的收益有限，需要另议方案（改 Mac 侧 SCK 配置不在本工程，官方 app 是黑盒）。另外「精准度」目前只加了几何复核量，没有改坐标换算——因为静态核查没找到几何 bug。**未连接手机、未做任何真机验证**，等用户统一测试。

---

## 二十、设置页对齐官方、侧滑返回、反向连接可行性（2026-12-09 11:45）

用户真机反馈：「这一版效果稳定很多，效果比之前好太多了」——第十九节的 native 异步喂帧 + 降频在体感上确实生效（仍缺数值，真机时读叠层）。同时提了三件事。

### 20.1 设置页为什么「和 iOS / Android 不一样」

之前 **P4 只补了设置项，没补设置页**：`AppPrefs.ets`（deviceName / showAnalytics / …）、设备名编辑、性能叠层开关、About 链接、权限说明是齐的，但全都塞在原来那个 POC 的「设置与诊断」只读指标面板顶部，标题、分区顺序、文案、层级都跟官方不同。官方的准绳是：

- iOS `OpenSidecarPhoneApp.swift:336` `SettingsView`：一个 `Form`，分区顺序为 Status / Name / Analytics / Permissions / Diagnostics / How to connect / Get the Mac app / About，工具栏 `Done`，Diagnostics 里是 `NavigationLink` → 独立的 `DiagnosticsLogView`。
- Android `SettingsDialog.kt:71` + `strings.xml`：注释明确写「The iOS receiver's SettingsView, laid out the same (sections, order, copy) but built from stock Android preferences」，Diagnostics 区是 `Preference` → `LogDialog`（连接日志文本 + Share）。

本轮按这两份逐条对齐，做成三层面板：

| 面板 | 内容 |
|---|---|
| `SettingsPanel`（入口按钮改叫「设置与帮助」，对齐 Android `settings_and_help`） | 状态 / 名称 / 分析 / 诊断（连接日志 + 详细指标两个可点行）/ 权限 / 如何连接 / 获取电脑端应用 / 关于；分区标题与 footer 文案取自 `Android/.../res/values/strings.xml` |
| `LogPanel` | 对标 `DiagnosticsLogView` / `LogDialog`：新等宽文本、复制（`@ohos.pasteboard`）、清空，打开时滚到最新一行。新增 `probe/EventLog.ets` 400 行环形缓冲，在 mDNS 注册、会话起停、连接/断开、画面开始结束、解码器重建、`sleeping`/`closing`、改名与叠层开关等 12 处埋点 |
| `MetricsPanel` | 原 POC 只读指标一个不少，退居「详细指标」子页；「调试控制台」入口保留 |

所有可点行统一用 `view/SettingsRow.ets` 的 `Button`（不是裸 `Row.onClick`）——此前在 `Scroll` 里裸 onClick 被手势裁判吞掉，链接点了没反应。设备名输入另拆成 `view/DeviceNameField.ets`，与官方 iOS `DeviceNameField`（`OpenSidecarPhoneApp.swift:377`）同理：Status 分区随每帧状态刷新，`TextField` 在输入中被重建会丢焦点（「要点两次才能编辑」），独立子组件自带 draft、不观察 session，500ms 轮询抢不走焦点。

**仍存在的差异，如实列**：① 官方 iOS 用摇一摇在流式传输中也能打开设置，鸿蒙侧目前只能从空闲页进入；② 官方连接日志是落盘文件 + 系统分享面板，我们是内存环形缓冲 + 复制（重启丢日志）；③ 官方是半透明 sheet 叠在画面上，我们是不透明全屏面板；④ iOS 的 App Store 评分行、Metal 渲染开关、跳转系统设置按钮是平台专有，Android 版也没有，故不做。

### 20.2 侧滑返回直接退出 app

根因不是「返回事件没处理」，是**根本没有页面栈**：整个 app 只有一个 `@Entry` 页面，所有界面都是 `visibility` 切换的层。系统侧滑返回走 router 默认逻辑 → 栈里没有可 pop 的页 → 直接销毁/后台化 ability，所以「除非到了首页，才能通过返回退出」这句其实是巧合（首页时也是同一次退出，只是看起来对）。

修法：`Index.ets` 新增 `onBackPress(): boolean`（`@Entry` 页面生命周期；华为开发者文档明确「当用户点击返回按钮或执行侧滑操作时触发」，返回 `true` 表示页面自己处理）。用单一 `@State panel` 表示栈：

```
PANEL_NONE(0) ← PANEL_SETTINGS(1) ← PANEL_LOG(2) / PANEL_METRICS(3) ← PANEL_DEBUG(4)
```

`onBackPress()` 逐层回退并 `return true`；只有 `PANEL_NONE` 时 `return false` 交给系统默认退出。同时清掉 `showDiag` / `showDebug` 两个布尔量，避免双源不同步；面板里的「完成」「‹ 返回」「关闭」都走同一个栈。

### 20.3 「手机点连接电脑」是否可行

**结论：协议层面可行，但不是「只是操作反向」，而且光改手机端做不到，必须改 Mac 端（或另起一个自制 Mac 常驻端）。官方 Mac app 现在不接受手机发起的连接。**

证据链：

- `PROTOCOL.md` §1：「**receiver listens** on TCP 9000 and advertises itself / **sender connects** to the receiver」，并写明该角色分配「**MUST be preserved**」；§2.1 接收端广播 `_opensidecar._tcp`，发送端 `NWBrowser` 浏览后拨号。README 也写「The phone listens and the Mac connects」。
- Mac 发送端源码 `Mac/MacSender.swift` / `Mac/OpenSidecarMacApp.swift` 只有 `NWConnection`（拨号）。唯一的 `NWListener` 在 `Mac/USBAccessory.swift:327`，是 AOA 附件的**本机回环中继**，不是 LAN 监听。所以「电脑端 app 开着」≠ 它可被连接。
- 但 **TCP 是全双工，消息方向由角色定，不由谁拨号定**：握手序列（§9 mermaid）是 `receiver → hello`、`sender → welcome + video`、`receiver → ping/touch`、`sender → pong/cursor`，`cursorPort` UDP 也仍是接收端监听、发送端拨。手机拨通后照旧先发 `hello`，Mac 照旧建虚拟显示器抓屏推流，协议语义一行都不用改。

要做成，需要：

| 端 | 改动 |
|---|---|
| Mac | 新增 LAN `NWListener` + Bonjour 广播（新服务类型，TXT 带 `id`/`pv`），accept 后按 sender 角色收发；重连策略从 Mac 侧移到手机侧；macOS 防火墙放行入站；单发送端服务单接收端的约束。官方源码 GPL-3.0 可取，但编译出来就不是「官方 app」了 |
| 手机 | `mdns.createDiscoveryService()` 浏览 + `resolveLocalService()` 解析 + `socket.constructTCPSocketInstance().connect()` 拨号——**鸿蒙 SDK 三个 API 都在**（已核对 `/Applications/DevEco-Studio.app/Contents/sdk/.../@ohos.net.mdns.d.ts:135` 与 `@ohos.net.socket.d.ts:1190`）；两端都要能发/收组播（Mac 侧是 Privacy & Security → Local Network，鸿蒙侧需 INTERNET/网络权限且同一网段）；手动输入 IP 兜底；并且不能再广播 `_opensidecar._tcp`，否则官方 Mac 会误拨到一个空监听 |
| 线缆 | USB 通道（usbmuxd / AOA）方向是硬的，只能 Mac 拨手机；反向仅 WiFi/LAN 可行 |
| 安全 | pv3 无认证无 TLS，Mac 开 LAN 监听等于同网段任何人可连；建议同时做配对码（官方 Roadmap #16） |

**不用改 Mac 的近似方案不够可靠**：Mac 端 `-host/-port` 可手动拨任意 TCP 端点（仍是 Mac 主动）；WiFi 自动重连只对「以前连过的设备」在**启动后 12 秒窗口内**有效（`wifiAutoConnectArmed` / `wifiAutoConnectDeadline`，`OpenSidecarMacApp.swift:280`），窗口过后手机重新广播并不会触发连接。因此「手机点一下就自动连上」在当前官方 Mac app 下做不到。

若是另一种理解——「把手机画面投到电脑上」——那是另一个产品：上游 `MacReceiver` 已实现「Mac 当显示器」，但要手机反过来当 sender 抓自己的屏，鸿蒙普通应用没有任意抓屏/造扩展显示器的能力，官方 Roadmap 也没有此项。

### 20.4 本轮验证

- `tests/run.sh` **25/25 PASS**（TouchGestures 12 + FrameTelemetry 13，本轮未动纯逻辑）。
- `DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk hvigorw assembleHap --mode module -p product=default --no-daemon` → **BUILD SUCCESSFUL，0 ERROR**，6.5s / 33 tasks；`CompileArkTS` 通过。遗留 WARN 全是既有 `getContext` / `animateTo` deprecated 与 may-throw，无新增。
- 产物 `harmony/entry/build/default/outputs/default/entry-default-signed.hap`（11:46，含 `设置与帮助` / `连接日志` / `DeviceNameField` 新符号）。
- 新增文件：`probe/EventLog.ets`、`view/SettingsRow.ets`、`view/DeviceNameField.ets`；修改 `pages/Index.ets`、`view/IdleView.ets`。
- **真机未测**，等用户统一测试。设置页与侧滑返回都是交互改动，必须上机确认；尤其 `onBackPress` 对侧滑手势的拦截、以及 `Scroll` 内 `Button` 行的点击是否都生效。

## 二十一、概念纠正：系统侧滑手势 ≠ 屏幕内触摸转发（2026-12-09 14:05）

用户指出路径 B 设计稿把两个正交层级混为一谈，此处明确区分，**后续任何分析不得再把二者叠在一起**：

| 层级 | 事件 | 作用对象 | 存在条件 |
|---|---|---|---|
| **OS 系统层** | 手机系统原生侧边滑动返回手势，**屏幕左右两侧边缘均可触发** | 页面栈 / 路由（`@Entry onBackPress` 或 `NavPathStack` 出栈）；系统统一投递返回事件，不携带侧别信息 | 任何页面、任何连接状态都存在；系统级能力，app 不可自定义或禁用 |
| **App 内容层** | 手指落在画面上的 `onTouch` → `TouchGestures` → TCP → Mac `InputInjector` 鼠标事件 | 视频区内容 | **仅已连接且正在显示 Mac 画面时** |

用户反馈的场景是「**没有连接的时候，纯设置界面和首页，没有接入数据**」——此时无 `VideoLayer`、无画面、无 `onTouch` 回传链路，内容层完全不工作。因此：

1. 此前 B 稿列的「① 触摸透传冲突（最高风险）：系统侧滑手势抢占要转发成 Mac 鼠标的触摸」是**臆造的冲突**，作废。据此得出的「B 压在历史故障点 / 建议走 A」结论一并作废。
2. 此前把 B 的头号卖点定为「`NavDestinationMode.DIALOG` 透明浮层 + 下层视频持续渲染」同样跑偏——**下层是未连接的首页 IdleView，根本没有视频**；未连接纯 UI 场景用 `STANDARD` 全屏页即可，不需要 DIALOG，也不存在 XComponent 出帧问题。
3. B 真正对症的恰恰是用户抱怨的「侧滑直接退出 app」：`NavPathStack` 是系统原生返回栈，由系统手势直接驱动出栈；A 是手写 `onBackPress()` 模拟。

**校正后的真实差异**：A 与 B 都完全不碰解码 / 协议 / 坐标换算 / 触摸转发链路；B 剩余风险只有页面结构层（根容器 `Stack`→`Navigation`、返回回调去重、`@State`→跨 NavDestination 状态传递、Split 600vp 阈值、`systemTransition` API 14）。A 的优势收窄为「改动面最小、当天可验收」。**B 从「高风险缓做」变为「干净可选项」**，A/B 选择权交回用户。

本轮产物：`design/settings-redesign-nav.html`（v2 场景校正，35 处替换）、`design/settings-redesign.html`（补场景界定行）、`design/settings-redesign-nav.v1.bak.html`（v1 备份）。**未改动任何 ArkTS 代码，未编译，未连真机**。校验：html.parser 无未闭合/mismatch、关键 id 齐全、`node --check` JS 语法通过，10 项旧错误表述残留计数全为 0。

### 21.1 补充：HarmonyOS 侧滑返回是左右双侧，不是只有左边（2026-12-09 14:38）

用户再次纠正：「鸿蒙系统的侧边滑动返回是两边都可以，并不是只有左边才可以」。B 稿 v2 里把系统手势区只画成左边缘一条竖带、文字通篇写「左边缘」，是错的。华为开发者论坛 HarmonyOS 6 版块有用户帖「能不能让左滑右滑不全是返回上一级」，官方回复「系统级功能暂不支持自定义」——印证**左右两侧屏幕边缘都可触发返回，且触发侧别由 OS 决定，app 既不能限定到单侧也不能禁用**。

这对设计的实际约束：

1. 设计稿**不得只画单侧手势带**，也不得把返回箭头/按钮画成暗示「仅左侧可滑」。B 稿 v2.1 已改为左右两条蓝色手势带 + 双侧标注，尺寸标注同步补右边缘说明。
2. `onBackPress()`（路径 A）与 `NavPathStack`（路径 B）收到的都是**同一个系统返回事件，不携带「从哪侧来」**，因此两条路径天然对双侧一视同仁，**双侧事实不改变 A/B 判断**，只影响真机验收——左、右边缘各测一次，行为应一致。
3. 本条与第二十一节的层级区分是两件事：层级区分说的是「OS 手势 vs 内容层 onTouch 转发」，双侧说的是「OS 手势的触发范围」。两次都不得混为一谈。

v2.1 改动：`design/settings-redesign-nav.html`（15 处替换，CSS 手势带改双侧、DOM 加左右两条、标注、00 节补事实与来源、01/03/04/05/06/07 节、JS toast）、`design/settings-redesign.html`（3 处：场景界定 / 侧滑返回 / 验收清单）、`design/settings-redesign-nav.v2.bak.html`（v2 备份）。**未改动任何 ArkTS 代码，未编译，未连真机**。

## 二十二、路径 B 落地：Navigation / NavPathStack 重构（2026-12-09 20:12）

用户选定「按路线 B 开发」。**本轮只改 `harmony/entry/src/main/ets/pages/Index.ets` 一个文件**，解码 / 协议 / 坐标换算 / `onTouch → Mac 鼠标` / native 主链路文件修改时间全部早于本轮，零改动。

### 22.1 改了什么

- 引入 `NavPathStack`（`pathStack`），build 根容器从 `Stack` 换成 `Navigation(this.pathStack)`；原 `Stack` 里的 `VideoLayer` / `IdleView` / `StreamingHud` / `PerfOverlay` **原样搬进 NavBar 槽**，surface 与触摸转发链路不变。
- 删除 `PANEL_NONE…PANEL_DEBUG` 五个常量与 `onBackPress()`（路径 A 手写面板栈 + 拦截返回）。系统侧滑返回由 `NavPathStack` 消费：`NavDestination.onBackPressed` 默认 `false` = 回退一页，栈空才退出 ability。华为开发者论坛明确 `onBackPressed` 同时拦截**系统侧滑（左右双侧）**与标题栏返回键——所以这里不能再有第二个返回消费者，否则连退两级。
- 四个面板改为 `NavDestination`：`settings` / `log` / `metrics` / `debug`，由本地 `@Builder DestinationBuilder(name)` 集中构建，`.navDestination((name) => ...)` 注册。官方资料确认**本地 builder 模式不需要 `routerMap`/`router_map.json`**（只有系统路由表 / 跨包模式才要）；已核对华为官方 `arkts-navigation-jump` 与踩坑实录的示例同构。
- **状态零迁移**：所有 destination builder 都从 `struct Index` 自身调用，直接共享原有 `@State`（`settings` / `logText` / `stats` / `sessionState`…），**未引入 `@Provide`/`AppStorage`**。这是本轮改动面能收敛到一个文件的根本原因。
- `PanelHeader`：返回按钮 → `pathStack.pop()`（一层）；「完成」→ `pathStack.clear()`（回首页）；每个 destination `.hideTitleBar(true)`，避免系统标题栏与自定义头部叠两层。
- `DebugConsole` 从常驻 `visible` 切换改为 `DebugDestination` 按需挂载，`visible: true`；`onClose` → `closeTopPanel()`。
- `Navigation` 用 `NavigationMode.Auto`（≥600vp 平板/折叠屏 Split），`hideNavBar(false)` 保留首页常驻。

### 22.2 为什么没有 DIALOG

设计稿 v2.1 已界定：设置页/首页是**未连接、无画面**的纯 UI 页，下层没有视频 surface，`NavDestinationMode.DIALOG`（透明浮层）没有对象，故用默认 `STANDARD` 全屏页，也不存在 XComponent 出帧风险。

### 22.3 验证

- `DEVECO_SDK_HOME=/Applications/DevEco-Studio.app/Contents/sdk hvigorw assembleHap --mode module -p product=default --no-daemon` → **BUILD SUCCESSFUL，0 ERROR**（首次 2 个 `arkts-no-any-unknown`：SDK `navDestination(builder: (name, param: unknown) => void)` 的 `unknown` 不能写进源码；因不用 param，直接省略第二参数，函数参数少可赋给多的签名）。
- `tests/run.sh` **25/25 PASS**（TouchGestures 12 + FrameTelemetry 13，本轮未动纯逻辑）。
- HAP：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`（20:12）。ABC 字节码含 `DestinationBuilder` / `pathStack` / `navDestination` / `settings` / `metrics` / `debug`。
- 备份：`/tmp/Index.ets.bak-pathB-201029`。

### 22.4 真机回归清单（必须上机，未做）

1. **左右双侧边缘**分别侧滑：设置 → 日志 → 指标 → 调试逐层返回，回首页后再侧滑才退出 app；两侧行为一致。
2. **返回回调去重**：确认没有「一次侧滑连退两级」（`@Entry onBackPress` 已删除，只留系统栈）。
3. **surface 不重建**：进入/退出设置前后 `framesRendered` 连续增长，不出现黑屏或重新 `hello`。
4. **状态仍实时**：设置页停留时连接状态、诊断计数、日志内容随 500ms 轮询更新，无 stale 值。
5. **Split 阈值**：手机竖屏（约 360vp）不走分栏；平板/折叠屏 ≥600vp 时的 NavBar 布局另行验收。
6. **悬浮/转场**：`systemTransition` 默认动画与 `hideTitleBar(true)` 下自定义 `PanelHeader` 不重叠。

**影响端范围：仅鸿蒙端（ArkTS 单端）**，H5 / 微信小程序 / iOS / Android 四端不受影响。未连真机。

## 二十三、路径 B 真机首测修复：设置页白屏 + 侧滑退出（2026-12-09 23:43）

用户真机反馈两个现象：① 进入设置页一片空白，只有左上角一个返回按钮；② 左右侧滑返回都直接退出 app。**两个现象同源，根因是 @Builder 的注册方式。**

### 23.1 根因

华为官方机制：`pushPathByName` **只把 name 入栈，不校验页面是否存在**；页面渲染完全靠 `.navDestination()` 绑定的 builder 按 name 匹配。builder 未命中时"不渲染任何内容"，系统补一个带标题栏返回箭头的空壳 NavDestination——正是"空白 + 左上角返回按钮"。因为没有真实 NavDestination 承载，返回事件无页面可消费，冒泡到 ability → 侧滑直接退出。

我第一版为绕开 `arkts-no-any-unknown`（SDK 签名 `(name, param: unknown)` 的 `unknown` 不能写进 ArkTS 源码），把注册写成了箭头函数包装：`.navDestination((name: string) => { this.DestinationBuilder(name) })`。这样 ArkUI 把 `@Builder` 当普通函数调用，**UI 描述挂不到 builder 上下文**，内容不渲染。华为开发者论坛"Navigation组件设置hideTitleBar后页面为什么白屏"帖与"ArkUI Navigation 路由踩坑实录"均确认标准写法是**直接传 builder 引用** `.navDestination(this.PageMap)`。

### 23.2 修复（仅改 `Index.ets`）

- `.navDestination((name) => { this.DestinationBuilder(name) })` → **`.navDestination(this.DestinationBuilder)`**（直接传引用；少参方法可赋给 `(name, param: unknown)` 签名，编译通过）。
- `DestinationBuilder` 加 `else` 兜底分支：任何未命中 name 显示"页面未找到 route: xxx"，不再静默白屏（ArkTS builder 体内只能有组件声明，`EventLog.append` 语句会因"does not meet UI component syntax"编译失败，已移除）。
- `NavDestination.onBackPressed` 记一条 `EventLog` 后 `return false`（默认出栈），便于真机从"连接日志"确认返回事件是否到达页面。

### 23.3 验证与待复测

- `assembleHap` BUILD SUCCESSFUL；`tests/run.sh` 25/25 PASS；HAP 23:43，ABC 含 `DestinationBuilder` / `navDestination`。
- 备份 `/tmp/Index.ets.bak-navblank-234247`。
- **仍需真机确认**：① 设置页内容正常显示；② 左右双侧侧滑逐层返回而非退出；③ "连接日志"里能看到 `返回事件: settings` 等记录（证明事件到达 NavDestination）。若仍白屏，看是否出现兜底页的 `route: xxx`，据此判断 name 是否漂移。未连真机。

**影响端范围：仅鸿蒙端。**

## 二十四、路径 B 视觉落地：按设计稿重做设置页（2026-12-09 23:51）

用户真机反馈"界面还是旧的界面，按设计线路 B 设计的界面在哪里"——上一轮路径 B 只落了**导航架构**（Stack→Navigation），设计稿的**视觉一行没落地**：当时把"架构"和"视觉"拆成两件事，只交了前者。本轮补齐视觉，**未动解码/协议/坐标/onTouch 主链路**。

### 24.1 按 design/settings-redesign-nav.html 落地的内容

- **深浅双模式色彩资源**：新增 `resources/base/element/color.json` 与 `dark/element/color.json`，各 22 个 token（页面 `#F1F3F5/#0E1013`、卡片 `#FFF/#1C1F24`、强调蓝 `#0A59F7/#5291FF`、三级文字、分割线、5 组图标语义色、状态色）。替换掉旧的全硬编码紫黑（`#6C6CFF`/`#0A0A0D`）。`start_window_background` 同步改为浅色。
- **新建视图组件**：`view/SettingsGroup.ets`（12.5fp 分组标题 + 16vp 白卡 + 11fp 脚注）、`view/SettingItem.ets`（28vp 圆角语义图标 + 16fp 主标题 + 12fp 副标题 + 右箭头/标准 Switch + 52vp 行高 + inset 54vp 分割线；跳转行用 Button 保点击识别）、`view/StatusHero.ets`（状态主卡：logo/名称/版本徽章/连接状态点+徽章/监听·连接·画面三指标）。
- **重写 `SettingsPanel`**：30fp 大标题 + 状态主卡 + 设备 / 诊断 / 连接与帮助 / 关于 四个语义分组卡片，分组顺序与文案对齐官方 Android strings.xml。
- **重写 `LogPanel`**：大标题 + 复制/清空工具行 + 16vp 白卡日志区 + 内存说明脚注。
- **`MetricsPanel`**：加大标题，全部指标行包进白卡，`InfoRow` 改资源色 + inset 分割线，操作/调试按钮改白卡蓝字。
- **`InfoRow` / `DeviceNameField`**：改用资源色与鸿蒙字阶；设备名输入保持独立组件（防 500ms 轮询抢焦点）。
- **标题栏**：`PanelHeader` 改为系统风格（‹ 箭头 + 17fp 标题 + 右侧完成，系统蓝）。**未用 `NavDestination.menus()`**——`NavigationMenuItem.action` 涉及 ArkTS 对象字面量兼容风险，视觉已由自定义栏对齐稿；OS 双侧侧滑仍独立工作。

### 24.2 未做的（如实说明）

- **未用沉浸式 `titleMode(Free)` 滚动收缩大标题**：`titleMode` 是 `Navigation` 的属性，`NavDestination` 没有，稿里 30fp 大标题因此做成固定视觉锚点，不随滚动折叠。
- **未改首页 `IdleView`**：它是未连接时的底层首页（设计稿里只是下层示意），且视频态与 VideoLayer 叠放，本轮改动范围收敛在设置/日志/指标三个"设计稿页面"。
- **图标用 Unicode 语义符号 + 彩色圆角容器**：SDK 内可确认的 `sys.symbol` 名有限，不臆造资源名导致运行时空白。

### 24.3 验证

- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**（中途一处 `Row` 无 `minHeight` 属性，改固定 52vp 行高）；`tests/run.sh` **25/25 PASS**。
- HAP 23:51；ABC 字节码含 `SettingsGroup` / `SettingItem` / `StatusHero` 新组件。
- 改动 8 个文件：2 个 color.json + 5 个 view + `Index.ets`。
- **真机未测**：需确认浅/深主题切换、卡片圆角与间距、Switch 与跳转行点击、Tab/手势条安全区。影响端范围：仅鸿蒙端。

## 二十五、路径 B 收尾：图标 SVG 化 + 首页配色统一 + 大标题滚动收缩（2026-12-10 00:06）

用户真机反馈「界面正常了，没有做的继续做」——上一轮设置页视觉已验收通过。本轮把 README 24.2 明确标注「未做」的三项全部补齐，**未动解码/协议/坐标/onTouch 主链路**。

### 25.1 三项落地内容

1. **设置页图标换成矢量线性图标**：SDK 里可确认的 `sys.symbol` 引用名只有 `ohos_wifi` / `ohos_lungs` / `chevron_*` 几个示例（查 `hm_symbol_config_next.json` 有 4693 个 glyph，但无可靠资源名映射；臆造会在真机运行时空白）。改用 ArkUI `Path` 组件直接渲染 design 稿的 SVG path（24×24 viewBox、stroke 1.8、round cap/join，scale 到 16vp），颜色绑定资源 token 自动跟随深浅。
   - 新增 `view/SettingIcon.ets`（9 个图标：perf/log/metrics/usb/wifi/rotate/monitor/device/hero + onAccent 白色变体）。
   - `SettingItem` / `StatusHero` / `DeviceNameField` 的 Unicode 符号（⌁≡▥⏚◉▯⊕⌂⌥▣▤）全部替换；`Index.ets` 各调用点 icon 改语义名。全工程已无遗留符号。
2. **首页 IdleView 配色统一**：原本硬编码紫黑（`#0A0A0D` / `#6C6CFF`），与浅色设置页割裂。5 个常量改为资源 token（od_page/card/accent/text_1/text_2/text_3/divider/status_fg/icon_teal），卡片加 divider 细边框保持层次。深浅双模式自动跟随。布局、视频叠放、onTouch 转发零改动。Navigation 根容器仍保持黑色——那是视频态 letterbox 留白，IdleView/设置页各自铺满覆盖。
3. **大标题滚动收缩**：`titleMode` 是 Navigation 属性、NavDestination 没有，用 UI 模拟。新增 `titleScroller` + `@State titleCollapsed`，`onScroll` 读 `currentOffset().yOffset`，24 进 / 8 出滞回，只在翻转时 rebuild（不在每帧重建，避免 120Hz 光标那套抖动）。大标题块 height 46→0 + opacity 淡出，`PanelHeader('设置', false, true)` 的栏标题同步淡入；子页面（日志/指标）标题始终显示。切换页面时 `pushDestination` 重置 collapsed。

### 25.2 验证

- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**（WARN 全是既有 getContext/animateTo deprecated）。
- `tests/run.sh` **25/25 PASS**（TouchGestures 12 + FrameTelemetry 13）。
- HAP 00:06；ABC 字节码含 `SettingIcon` / `onTitleScroll` / `titleCollapsed` / `strokeLineJoin` 与资源引用，确认改动进产物。
- 改动 8 个文件：新增 `view/SettingIcon.ets`，改 `SettingItem` / `StatusHero` / `DeviceNameField` / `IdleView` / `Index.ets`。
- **真机未测**：需确认矢量图标渲染正常（无空白）、深浅主题下首页与设置页配色一致、滚动时大标题收缩与栏标题渐显无跳变。影响端范围：仅鸿蒙端。

## 二十六、真机细节纠错：关于组行高 / 产品 logo / 日志对齐 / 帮助行点击（2026-12-10 00:55）

用户真机逐项比对设计稿后反馈四点。均为 **UI 层修复，未动解码 / 协议 / 坐标 / onTouch 主链路**。

### 26.1 关于组四行高度与设计稿不符
设计稿关于组：两行 `.kv` min-height 44vp，两行 `.row` min-height 48vp 且**无图标**。原实现 InfoRow 约 35vp、SettingItem 固定 52vp 且两行都带 monitor 图标。
- `InfoRow` / `SettingItem` 各加可选 `rowHeight`（InfoRow 0=原紧凑 36vp，SettingItem 默认 52vp）。
- 关于组传 `rowHeight: 44` / `48`，`OpenDisplay.app`、`GitHub 仓库` 去掉图标，保留 chevron。
- 其他组（设备 / 诊断 / 连接与帮助 / 指标面板 / 调试控制台）行高不变。

### 26.2 顶部 OpenDisplay 左侧图标换成产品 logo
设计稿里的线框显示器只是占位。`StatusHero` 改用 `Image($r('app.media.app_logo'))`（base/media/app_logo.png，512×512 透明底蓝色产品标记），44×44 圆角容器 + field 底色，移除 `SettingIcon` 引用。

### 26.3 连接日志居中
`LogPanel` 的日志 Scroll 没设 width，被外层 Column 默认 `alignItems(Center)` 压成文本宽度，整块看起来居中。修复：内层 Scroll `width('100%')`，显式 `textAlign(TextAlign.Start)`，外层 Column `alignItems(HorizontalAlign.Start)`。
`EventLog.read()` 本来就是 `lines.join('\n')` 的**正序**（旧→新，最新在底部），排序无需改；打开时 `scrollEdge(Bottom)` 定位到最新一行是官方行为，保留。

### 26.4 连接与帮助三行点击无响应
设计稿里 USB / WiFi / 旋转与触控是静态说明行（无 chevron），原代码默认 `trailing:'chevron'` + Button 但 onTap 空 → 假入口。
- 三行改 `trailing:'none'` 去掉误导箭头。
- 接 `promptAction.showDialog()` 系统弹窗展开说明，文案对齐上游官方（`iOS/OpenSidecarPhoneApp.swift:424-426` / `Android strings.xml:43`），另补旋转与触控的操作说明。

### 26.5 调试控制台的形态（不是删除）
路径 A 时 `DebugConsole` 是带 `@Prop visible` 的叠层浮窗；路径 B 把它改成独立 `NavDestination` 整页，入口仍保留在「设置 → 详细指标 → 调试」（`MetricsPanel` 底部按钮），四块能力（能力与广播 / 本地回放 / 会话动作 / 原始计数）一项没少。**浮窗不是被判定为不需要，是导航架构切换时的形态变更**；若需要边看画面边调试，可再改回浮窗叠层。

### 26.6 验证
- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**；`tests/run.sh` **25/25 PASS**；HAP 00:55 重新生成。
- 改动文件：`InfoRow.ets` / `SettingItem.ets` / `StatusHero.ets` / `Index.ets`。
- **真机未测**：关于组四行高度、logo 渲染、日志左对齐、三个帮助弹窗。影响端：仅鸿蒙。

## 二十七、图标"只剩一个小点"修复：Path 无 viewBox，按边界框归一化（2026-12-10 09:06）

用户真机截图反馈：设置页每个标题前的图标都缩成一个小点，看不清。放大截图确认图标**画出来了**（能看到折线/USB 插头轮廓），但只占 28vp 图标容器的一小部分。

### 27.1 根因
ArkUI `Path` 组件**没有 SVG 的 viewBox 缩放语义**：`width(24).height(24)` 只是 24vp 画布，`commands` 坐标就是 vp，不会自动铺满画布。设计稿的 path 在 24×24 坐标里实际边界框只有约 10×14 ~ 20×19（占画布一半）；再叠加 `.scale(0.667)` 二次缩小，最终图标长边只有 8~12vp，在 28vp 容器里就成了"小点"。

### 27.2 修复
`view/SettingIcon.ets` 新增 `iconScale()`，按每个图标的**实际边界框**分别归一化，让长边落在 16~18vp（perf 1.0 / log 1.0 / metrics 0.9 / usb 0.95 / wifi 0.9 / rotate 0.9 / monitor 0.95 / device 1.0）。`scale` 围绕 24vp 画布中心（50%,50%），不会越界裁边；`strokeWidth` 改为 `2 / iconScale()` 做反向补偿，保证缩放后线宽仍约 2vp，不因放大而变粗。

### 27.3 验证
- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**；`tests/run.sh` **25/25 PASS**；HAP 09:06。
- 改动仅 `view/SettingIcon.ets`。影响端：仅鸿蒙。
- **真机未测**：需确认八个图标在 28vp 容器里清晰可辨、无裁边、线宽一致。

## 二十八、图标小点二次修复：改用 SVG 资源 + Image（2026-12-10 09:10）

第 27 节用 `Path` + 自算 `iconScale` 的方案真机无效——用户反馈「还是跟刚才一样，缩在小小的角落里」。重新放大截图确认：图标**画出来了但缩在容器左上角、只有约 1/4 大**，说明 `scale()` 的中心在 Path 组件上未落在画布中心，改 scale 值不解决「偏角落」。

### 28.1 根因（纠正第 27 节的判断）
ArkUI `Path` 没有 SVG 的 viewBox 语义：`commands` 坐标即 vp，`width/height` 只是画布；对 Path 施加 `scale()` 时中心点按组件自身算，导致图形缩向左上角。靠调 `scale` 值与 `strokeWidth` 补偿都不可靠，**不能再用内联 Path 承载设计稿图标**。

### 28.2 方案
- 生成 8 个 SVG 图标资源（`ic_perf/log/metrics/usb/wifi/rotate/monitor/device.svg`），每个 viewBox 紧贴图标实际 bbox（填充率 81–91%），stroke 2、round cap/join。
- `resources/base/media/` 与 `resources/dark/media/` 各一套，stroke 颜色取对应 token 色值（blue/teal/orange/violet），深浅主题随系统切换。
- `view/SettingIcon.ets` 重写为 `Image($r('app.media.ic_*')).width(20).height(20).objectFit(ImageFit.Contain)`。SVG 的 viewBox 负责等比缩放与居中，彻底不依赖 Path/scale。28vp 图标容器是调用方 SettingItem 提供的，20vp 图形在其中居中留白。

### 28.3 验证
- 纯 Python 解析各 SVG 路径 bbox，确认 viewBox 填充率 81–91%（图标会铺满且不裁边）。
- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**；`tests/run.sh` **25/25 PASS**；HAP 09:10。
- `unzip -l` 确认 `resources/base/media/ic_*.svg` 与 `resources/dark/media/ic_*.svg` 均打进 HAP。
- 改动：重写 `SettingIcon.ets`，新增 16 个 SVG 资源。影响端：仅鸿蒙。
- **真机未测**：需确认图标居中、大小约为容器 3/4、深浅主题颜色正确。第 27 节的 `iconScale` 判断已作废，以本节为准。

## 二十九、设置页底部白边：沉浸式铺底覆盖全部 destination（2026-12-10 09:23）

用户反馈「底部有个白边，使用鸿蒙沉浸式预览，不要底部的白条遮挡」。截图确认：设置页最底部露出系统手势导航条的白边；首页没有，因为 `IdleView` 根 Column 早就显式加了 `.expandSafeArea([SYSTEM],[BOTTOM])`。

### 29.1 根因
冷启动与退出串流都走 `setImmersive(false)` → `setWindowLayoutFullScreen(false)`，窗口布局避让系统栏。此模式下 `NavDestination` 虽在 API 11+ 默认带 TOP+BOTTOM expand，但真机仍被压制、底部露白；设置/日志/指标各 panel 根 Column 也没显式铺底。**首页没白边正是因为 IdleView 显式铺了底**——照搬这套写法即可，不用改窗口全屏策略。

### 29.2 改动（纯 UI，未动主链路）
- `DestinationBuilder` 的 `NavDestination` 加 `.expandSafeArea([SYSTEM],[BOTTOM])`，一处覆盖 settings/log/metrics/debug/404 全部子页。
- `SettingsPanel` / `LogPanel` / `MetricsPanel` 三个根 Column 各加同样铺底（内层 100% 高度相对 destination 内容区，双保险）。
- **TOP 故意不 expand**：状态栏保持可见（截图里 08:59/电量正常），只把页面底色铺到手势指示条下方。视频态的全屏 letterbox 逻辑完全没碰。

### 29.3 验证
- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**；`tests/run.sh` **25/25 PASS**；HAP 09:23。
- `expandSafeArea` 现共 5 处（NavDestination + 三 panel + IdleView）。
- 改动仅 `Index.ets`。影响端：仅鸿蒙。
- **真机未测**：需确认设置/日志/指标/调试页底部白边消失、状态栏仍可见、视频态黑边未受影响。

## 三十、底部白条第三次修复：窗口层全屏布局（第 29 节作废，2026-12-10 09:38）

用户反馈第 29 节「NavDestination + panel 加 expandSafeArea」仍然无效。查华为官方架构文档后确认前三次方向都错了，本节为最终结论。

### 30.1 官方事实（决定性）
- **`setWindowSystemBarProperties` 的 `navigationBarColor` 只对传统三键导航栏生效，对全面屏手势导航条无效。**
- **全面屏手势区默认透明**，透出的是 App 画在底下的内容色。看到白边 = **界面没有延伸到那块区域**，而不是系统画了白条去遮挡。
- 让界面延伸下去的唯一开关是 `setWindowLayoutFullScreen(true)`（取消系统默认避让）。
- `expandSafeArea` 只扩展**绘制**、不扩展**布局**，且要求组件边界本就贴着安全区，还**不向父子传递**——窗口非全屏时 NavDestination 边界根本到不了底部，前三次在 UI 层补 expand/ignore 全部无效。

### 30.2 佐证
串流态 `setImmersive(true)` 一直是 `setWindowLayoutFullScreen(true)`，**从来没有被反馈过白边**；非串流态 `setImmersive(false)` 是 `false`，每次都白边。一正一反正好印证开关在窗口层。

### 30.3 最终改动（纯 UI/窗口配置，未动解码/协议/坐标/触摸主链路）
`setImmersive(on)`：
- 两种状态都 `await win.setWindowLayoutFullScreen(true)`（关键）。串流态仍 `setWindowSystemBarEnable([])` 隐藏所有栏，非串流态 `['status']` 保留状态栏。
- 新增 `@State topInsetVp`：全屏布局下内容从物理顶部起，会在可见状态栏底下；非串流时读 `win.getWindowAvoidArea(TYPE_SYSTEM).topRect.height` 经 `px2vp()` 存为顶 padding，串流时置 0。
- `build()` 的首页 Stack 与 `NavDestination` 各加 `.padding({ top: this.topInsetVp })`：顶部视觉与之前一致，底部**不 padding**，让页面底色透到透明手势区。

**清理**：撤销第 29 节在 NavDestination/根 Navigation 加的 `ignoreLayoutSafeArea`/`expandSafeArea`，以及三个 panel 根 Column 的 `expandSafeArea(BOTTOM)`——全屏布局下冗余，避免布局二次延伸。

### 30.4 验证
- `assembleHap` **BUILD SUCCESSFUL / 0 ERROR**；`tests/run.sh` **25/25 PASS**；HAP 09:38。
- 改动仅 `Index.ets`。影响端：仅鸿蒙。
- **真机未测**：需确认 ① 设置/日志/指标/调试页底部白边消失（应透出页面浅灰）② 顶部状态栏与内容间距和之前一致 ③ 串流态全屏 letterbox 未回退 ④ 手势导航仍可用（从底部上滑返回/进桌面）。

---

## 三十一、macOS 客户端拉到本地并加 hdc 传输（2026-12-10 14:45）

按「从 GitHub 拉一个 macOS 客户端代码到本地、在当前项目里按计划开发」执行。上游 `peetzweg/opendisplay`（GPL-3.0）的 Mac 端就是发给虚拟显示器推流的发送端，官方 `/Applications/OpenDisplay.app` 即它的发行版；此前只读源码、从没进过工程（16.1）。

### 31.1 拉取

```
git clone --depth 1 --single-branch https://github.com/peetzweg/opendisplay.git macos
```

- 目录 `macos/`，commit **`85644ad96bd595821222c14c1b7a2219aa20e84c`**（2026-12-09 11:06 UTC），16 MB。
- 浅克隆只要当前 Mac 端代码，不带 610 文件的历史；需要更早提交时 `git fetch --unshallow`。
- `macos/` 已加入根 `.gitignore`：它自带 `.git`，嵌进 `opendisplay-harmony` 会变成不可提交的子仓库。
- 工程配置 `project.yml`（XcodeGen），三个 target：`OpenSidecarMac`（发送端）/ `OpenSidecarMacReceiver` / `OpenSidecariOS`；Mac 端 20 个 Swift 文件，`MacSender.swift` 3269 行。

### 31.2 按计划做的第一项：hdc 传输分支

计划来源是 8.4 与 issue #148：鸿蒙设备的 HDC（`12d1:5000`）既不说 usbmuxd 的 plist，也不响应 AOA 的 51/52/53，官方两条 USB 路径都不覆盖；正解是在 Mac 端加一条 hdc 分支，把 `hdc fport` 的 loopback 端口直接交给 `MacSender`。PR #129（ADB 支持，OPEN）是同一形状的现成模板：新增一个 `Mac/Adb.swift` + 改 `OpenSidecarMacApp.swift` 接线。

**新增 `Mac/Hdc.swift`**（对标 `Adb.swift`）：
- `Hdc.executableURL()`：`DEVECO_SDK_HOME`/`HOS_SDK_HOME`/`OHOS_SDK_HOME` → `default/openharmony/toolchains/hdc`、DevEco 固定路径 `/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc`、`~/Library/Huawei/Sdk/...`、PATH、Homebrew 两处；GUI app 不继承登录 shell 的 PATH，必须自己找。
- `parseTargets`：`hdc list targets -v` 实测格式 `<key>\t<USB|TCP>\t<Connected|Offline>\t<host>\t<hdc>`，跳过 `[Empty]`/`[Fail]` 行。
- `parseForwards`：`hdc fport ls` 每行 `tcp:<local> tcp:9000 [Forward]`，空表是 `[Empty]`。
- **与 adb 的关键差异**：hdc 没有 `tcp:0` 自动分配。改为自己 `socket()/bind(127.0.0.1:0)/getsockname()` 拿端口再释放，然后 `hdc -t <key> fport tcp:<port> tcp:9000`；释放到 hdc 接管之间的竞态由 watcher 下一轮重试兜底。
- `HdcDeviceWatcher`：2s 轮询（hdc 无插拔通知 API），每设备持有一个自有 forward，退出时 `fport rm` 回收；记住上次端口，短暂掉线重连沿用同一 loopback 端点。

**改 `Mac/OpenSidecarMacApp.swift`**（接线，逐处对齐 PR #129）：
- `ConnectionTarget` 加 `.hdc(serial:localPort:)`，`sessionID = "hdc:<key>"`；`DeviceSession.onHDC` 让传输标签显示 `HDC`。
- `SenderController` 加 `hdcDevices` / `hdcAvailable` / `hdcWatcher`，`applicationWillTerminate` → `shutdown()` 停 watcher 并清 forward。
- `autoConnect()` 对 `device.ready` 的设备自动连（`usbDisabled` 复用同一份退出名单，与 ADB 版一致）；`activeSession(coveringHDC:)`、`sameDevice(_:HdcDevice)`、`cabled()`、`dedupeSessions()`、`label(for:)`、`disconnect()` 全部加 `.hdc` 分支。
- `connect(to:)` 把 `.hdc` 翻成 `.tcp(.hostPort("127.0.0.1", localPort))` —— 上层 hello/welcome/streamConfig/HEVC 一字不改，USB 只换底层管道（8.4 的归一结论）。
- `DeviceEntry` 加 `hdcTarget`，`preferredTarget` 顺序 `USB → HDC → WiFi`，设备行显示 `HDC` 徽标；找不到 hdc 时列表下方提示装 DevEco Studio。

### 31.3 验证（诚实边界）

- `swiftc -parse Mac/*.swift Shared/*.swift` **通过**（语法层）。
- **本机没有 Xcode**：`xcode-select -p` 指向 `/Library/Developer/CommandLineTools`，`/Applications` 下无 `Xcode.app`，`xcodebuild` 直接拒绝执行；`swiftc -typecheck` 也被这套 CLT 工具链的 `-target-arch-variant` 报错挡住。**因此未做编译、未跑单测、未真机联调**。类型层错误（如 switch 穷尽性）只能等 Xcode 装好后第一次构建暴露。
- 代码改动时间戳：`Hdc.swift` 新建；`OpenSidecarMacApp.swift` 9 处接线；根 `.gitignore` 加 `macos/`。

### 31.4 下一步（需要 Xcode）

1. App Store 装 Xcode（≥ 15，`deploymentTarget 14.0`），`sudo xcode-select -s /Applications/Xcode.app`。
2. `brew install xcodegen` → 在 `macos/` 执行 `xcodegen generate` → 打开 `OpenSidecar.xcodeproj`，先 `xcodebuild -scheme OpenSidecarMac build` 过编译。
3. 真机验：鸿蒙设备插线 → `hdc list targets -v` 为 `Connected` → 自动出现 `HDC` 行并连上 → Mac 建虚拟显示器、出画面；拔线后 forward 回收，重插沿用原端口。
4. 已知待验风险：hdc 3.2.0f 在设备 `Offline` 时 `fport` 直接 `[Fail]`（已实测），watcher 需等下一轮；多设备同时插时 `fport` 是否按 `-t` 隔离仍需实测；`hdc fport rm` 在设备离线时是否需要省略 `-t`（代码已做回退）。

## 三十二、先验证再改码：pv3 链路探针与 `-host/-port` 排水口（2026-12-10 15:20）

第 31 节写完发现一个方法论问题：`Hdc.swift` 是在「hdc 隧道能不能承载 HEVC 60fps」**还没有任何数据**的前提下写的。吞吐不达标，那 350 行 Swift 就是白写；达标，它才只是工程活。所以先补齐验证手段，把「写不写 Swift」变成数据驱动的决定。

### 32.1 概念校正：hdc 是第三条**发现与桥接**路径，不是第三种协议

现役两条 USB 路径都在解决同一件事——把设备上的 TCP :9000 搬到 Mac 的 loopback：

| 路径 | 机制 | 归一到 |
|---|---|---|
| iOS | usbmuxd 的 plist 协议，`Connect` 返回后同一 socket 变成透明字节管道 | `SenderTransport.usb(udid, port)` |
| Android | AOA，`51/52/53` 走 bulk 端点（PR #129） | `SenderTransport.accessory(serial)` |
| **HarmonyOS** | **`hdc fport` 把设备 :9000 映到 Mac 的 localhost 端口** | **直接是 `.tcp(.hostPort)`** |

hdc 能「原样复用」不是因为协议像，而是因为它**把设备端口映射成本机 TCP 端口**，于是 Mac 发送端里那条本来就存在的 `.tcp(...)` 分支拿来即用，`hello` / `welcome` / `streamConfig` / HEVC 推流 / 触控回传一个字节都不用改。macOS 上没有 RNDIS 驱动，所以「让 Mac 直接当 USB 网卡」这条路不存在——这也是为什么必须是第三条桥接，而不是换个协议。

### 32.2 零改动验证：`-host/-port` 是一条完整接线的排水口

`macos/Mac/OpenSidecarMacApp.swift` 里早就有手动 TCP 端点入口，注释写得很直白（238–241 行）：

```swift
// `-host x.x.x.x` / `-port n` bypass usbmuxd with a manual TCP endpoint
// (debugging escape hatch, e.g. an iproxy or SSH tunnel).
@Published var host = UserDefaults.standard.string(forKey: "host") ?? "127.0.0.1"
@Published var port = UserDefaults.standard.string(forKey: "port") ?? "9000"
```

它不是死代码：

| 位置 | 行为 |
|---|---|
| 523–531 行 `autoConnect()` | 启动时只要 `UserDefaults` 里有 `host` 就去拨 `.usb(udid: nil)` |
| 819–822 行 `connect(to:)` | `udid == nil` 且有 `host` → `transport = .tcp(.hostPort(host, port))`，绕开 usbmuxd |
| 737 行 `label(for:)` | 设备行显示 `Manual (127.0.0.1:9000)` |

这条通道本来是给 iproxy / SSH 隧道留的，**形态恰好就是 HDC 需要的**。所以 USB 链路今天就能验，零 Swift 改动：

```bash
# 1) 把设备 :9000 映到本机 :9000（-t 指定设备；多设备必须带）
hdc -t 4VF0225722012322 fport tcp:9000 tcp:9000

# 2) 带参数启动 App，它会拨本机 9000
open -a OpenDisplay --args -host 127.0.0.1 -port 9000
```

两个必须知道的细节：

- `-host/-port` 走的是 **NSArgumentDomain**（`UserDefaults.standard` 的命令行域），**只在本次启动有效，不写盘**。下次不带参数启动就回到 mDNS/USB 自动发现，不需要手动清理。
- 设备上必须先有接收端在监听：接收端是**监听方、也是先发 `hello` 的一方**（第五节踩坑第 1 条）。设备上没开 App，隧道通但 hello 永远不来，症状是 `watchdog: nothing from the phone for > 5s`。
- `hdc list targets -v` 显示 `Offline` 时 `fport` 直接 `[Fail]`（已实测），此时先解决调试授权/数据线，不要怀疑脚本。

顺带说明：#129 里那个「manual IP:port」输入框，做的其实是把这条只存在于命令行参数的通道搬到 UI 上——功能早就有了，只是没人能发现。

### 32.3 探针：`tools/pv3-probe.cjs`

`tests/` 里那套是离线单测（`run.sh` 编译 `TouchGestures`/`FrameTelemetry` 真身再断言），不碰网络。链路验证另起一个 Node 脚本，`tests/` 的风格，零依赖，不需要 ffmpeg：

```
node tools/pv3-probe.cjs --hdc                            # 握手 + 观察 ping 节奏
node tools/pv3-probe.cjs --hdc --flood                    # 再压隧道上限
node tools/pv3-probe.cjs --hdc --mbps 40 --seconds 20     # 定速：验证 40 Mbps 能不能稳住
node tools/pv3-probe.cjs --local 9100                     # 端点已经存在，只测它
node tools/pv3-probe.cjs --hdc --keep                     # 保留 forward，打印交给真 App 的命令
node tools/pv3-probe.cjs --hdc --json                     # 机器可读，存基线用
```

它扮演 **sender**：自己找 hdc（与 `Hdc.swift` 同序：`DEVECO_SDK_HOME` → DevEco 固定路径 → `~/Library/Huawei/Sdk` → PATH → Homebrew）、列 target、自己 `bind(127.0.0.1:0)` 取端口建 `fport`、拨号、收 `hello`、回 `welcome` + `streamConfig`、收到 `ping` 立刻回 `pong`，退出时 `fport rm` 回收（`--keep` 除外）。

**吞吐负载是安全的**：填 `0xAB` 的定长帧，不含 `00 00 00 01`，接收端 `stripFrame()` 找不到起始码就把整帧丢掉，**不进解码器、不上屏**；同时 `lastBytesAt` 被刷新，5 秒 liveness watchdog 反而不会误杀。所以可以放心压，不用摆一台能解码的设备在旁边。

实测输出（假接收端自测，验证脚本逻辑）：

```
握手    26 ms 内收到 hello
        id=fake-0001 pv=3 device=HarmonyOS
        panel=1276x2848 @2.975 cursorPort=9001 caps=hevc 1276x2848@60
        吞吐 15.2 MB / 3.04 s = 40.0 Mbps
        背压 drain 占 0%，单次最长 0 ms
        配速等待占 97.9%（越高说明这条通道越轻松地吃下 40 Mbps）
```

### 32.4 判读标准（对着 `StreamConfiguration.swift` 的码率定）

| 预设 | 目标码率 | 隧道要求 |
|---|---|---|
| Best | 18 Mbps | ≥ 36 Mbps 且背压 < 10%，才有余量吃 I 帧峰值 |
| Balanced | 10 Mbps | ≥ 20 Mbps |
| Fast | 6 Mbps | ≥ 12 Mbps |

三个指标一起看，别只看吞吐：

1. **吞吐**：`--flood` 的上限值。低于 18 Mbps 直接判死，别浪费几天改 Swift。
2. **背压**（`drain` 占比 / 单次最长）：>20% 或单次 >50 ms，说明隧道在限速，sender 会攒帧，端到端延迟会抖——吞吐够也会卡顿。
3. **控制面**（洪水期 `ping` 最大间隔）：>1s 说明推流把控制通道挤住了，触控/光标回传会一起卡。这一项是 hdc 「封装 + 单队列」最可能暴露的地方。

### 32.5 要不要改源码：取决于目标，不取决于技术

| 目标 | 结论 |
|---|---|
| 只自己用 / 小范围用 | **不改**。`hdc fport` + `-host/-port` 两条命令，包成 shell 脚本或 LaunchAgent 即可 |
| 要别人也能用 | **得改**。不能要求每个用户开终端跑 hdc 再带参数启动 App——这正是 #148 提的 `Mac/Hdc.swift`（31.2 已写） |
| 要合进上游 | **得改，且要等维护者表态**。#129（ADB）仍 OPEN，#131 在动同一批代码 |

撞车面是真实的：`connect` / `disconnect` / `ConnectionTarget` / `DeviceEntry` 这四处，#129 和 #131 都在改，谁后合谁 rebase。所以本地这版 `Hdc.swift` 先当**私有分支**用；真去上游提 PR 时，review 成本大概率高于代码本身。

### 32.6 顺序

先跑 32.2 两条命令 + 32.3 探针，拿数据：

- 吞吐达标 → `Hdc.swift` 继续（装 Xcode 过编译 → 真机联调，见 31.4）；
- 吞吐不达标 → **撤掉 `Hdc.swift`**，退回 WiFi，并把实测数字写进 #148 的回复里，别让维护者以为这条路没人试过。

### 32.7 真机实测（MAT `4VF0225722012322`，2026-12-10 14:52）

设备 `Connected`、接收端在设备上开着（`com.opendisplay.harmonypoc`，9000 LISTEN）。探针跑通了完整 pv3 握手，`hello` 与 mDNS TXT 的 id 一致。

| 项目 | 实测 |
|---|---|
| `hello` | `id=0b9f3b39-a347-402c-a240-c3823b94c986`、`pv=3`、`device=HarmonyOS`、`panel=2848x1276 @2.975`、`cursorPort=9001`、`caps=hevc 2848x1276@60` |
| 独占设备时握手 | **18 ms**（TCP 建立 17 ms + hello 1 ms） |
| App 正在会话时另开 forward | **3032 ms**（见下面第 1 条：这是抢占，不是隧道慢） |
| 隧道上限（`--flood` 15 s） | **185.1 Mbps**（347.3 MB / 15.01 s） |
| 40 Mbps 定速 20 s | 40.0 Mbps，drain **0%**，write p50 0.47 / p95 0.73 / max 1.27 ms，ping 2.05 s |
| 60 Mbps 定速 15 s | 60.0 Mbps，drain **0%**，write p50 0.43 / p95 0.73 / max 16.6 ms，ping 2.2 s |
| 空闲 ping 节奏 | **2000 ms**，中位与最长都是 2000（接收端定时器很准） |

**结论：hdc 隧道不是瓶颈。** 定速 40 Mbps 与 60 Mbps 都是零背压、控制面不被挤压，相当于 Best(18 Mbps) 的 2.2–3.3 倍余量；上限 185 Mbps 约为 Best 的 10×。HEVC 60fps 的真实码率连隧道的一半都吃不满。

三条必须记住的副作用：

1. **探针与 App 不能同时占同一台设备的 :9000**。独占时握手 18 ms；App 正在会话时再插一条 forward，新连接的 TCP 建立要 **3032 ms**（约 3 s，像是 hdc/接收端在等旧会话让位）。第一版文档把这条记成「冷 forward 要 3 秒」，是被这个抢占误导了——用 App 自测：建 forward 到 `connection ready` 只有 **102 ms**（15:04:31.946 → 32.047、15:05:57.606 → 57.708 两次都是）。所以 Mac 端不需要什么「预热 forward」的特殊处理，watcher 常驻即可。
2. **收尾必须是 FIN，不能 RST**。压测用 `socket.destroy()`（RST）退出后，接收端再接受新连接就发不出 hello，永久卡在「等待电脑连接」，只能重启 App。设备 hilog 证据：`NETSTACK: [socket_exec.cpp:2107] not find clientId` / `client fd is invalid`。改成 `socket.end()` + 等接收端消化完缓冲后，连续 6 轮新 forward 全部正常。**这是接收端（鸿蒙侧）的健壮性缺陷**：连接异常断开时没有清 clientId，也没有对新 accept 兜底重发 hello。暂定规避是发送端优雅关闭。
3. **上限压测会挤死控制面**：185 Mbps 不限速时 ping 间隔被拉到 9.4 s、单次 write 阻塞 102.9 ms。这只说明「塞满会排队」，不代表 18–60 Mbps 有问题——定速实测已经排除。

判据修正：接收端的 ping 是**固定 2 s 节奏**，所以「控制面被挤住」要按基线倍数判（> 1.8× 且 > 3.5 s），不能按 >1 s 的绝对值判，否则 2.0 s 的正常间隔会被误报。

### 32.8 分发：用户必须装 DevEco 吗？

不必。DevEco Studio 只是一个 10 GB 的发行载体，hdc 本身是自包含的：

| 事实 | 值 |
|---|---|
| `hdc` 二进制 | **6.1 MB**，`Ver: 3.2.0f`，Mach-O **arm64 only**（这套 SDK 里没有 x86_64 切片） |
| 依赖 | 只有同目录的 `libusb_shared.dylib`（**188 KB**，LGPL-2.1）+ 系统 `libc++`/`libSystem` |
| 签名 | Huawei `TeamIdentifier=TZEA3TN37Q`，hardened runtime（`flags=0x10000`），无额外 entitlement |
| 设备侧 | `hdcd` 是 HarmonyOS 内置守护进程，**用户在设备上不需要装任何东西** |
| 许可 | hdc 随 OpenHarmony 以 Apache-2.0 分发；`toolchains/NOTICE.txt` 只额外声明 libusb(LGPL-2.1) 和 libxml2 |

所以三档：

| 方案 | 用户成本 | 我们要做的 |
|---|---|---|
| **A. 打包进 App**（推荐） | 零安装 | `hdc` + `libusb_shared.dylib` 放进 `Contents/Resources/bin/`（共 **6.3 MB**），`Hdc.executableURL()` 先查 bundle 内，再退回 DevEco/PATH；两者都签名（LGPL 动态链接合规 = 独立 dylib 可替换 + 附许可文本） |
| B. 检测已装 DevEco | 装 10 GB IDE | 就是 31.2 的现状：找到就用，找不到提示装 DevEco |
| C. 不打包也不引导 | 要用户自己开终端 | 只适合 32.5 里「自己用」那一档 |

打包的两个硬约束：**arm64 only**（Intel Mac 得另找 x86_64 的 hdc，或干脆不支持）；**每次改 SDK 版本都要重打包并重签**（hdc 与设备端 `hdcd` 的协议版本要匹配，3.2.0f 对 HarmonyOS 6.x 已验证）。

## 三十三、不装 Xcode 也能构建，并且真机跑通了（2026-12-10 15:06）

目标是「纯本地客户端、不上架」，所以先问了一句：非要装 Xcode 吗？实测答案：**不需要**。Xcode 提供的是便利，不是能力。

### 33.1 免 Xcode 的构建路径

```bash
macos/tools/no-xcode/build.sh          # 构建 + ad-hoc 签名
macos/tools/no-xcode/build.sh --open   # 构建完直接启动
```

产物 `macos/build/OpenDisplay Dev.app`，脚本做的事只有四步：`swiftc` 编 Sparkle 存根 → `swiftc` 编全部源文件 → 手写 `Info.plist` 组 bundle → `codesign --force --sign -`。`codesign`、`swiftc` 都在 Command Line Tools 里，`xcodegen`/`xcodebuild`/`actool`/XCTest 一个都不需要。

三个必须知道的坑：

1. **必须显式指定 SDK**。本机 Swift 6.3.3 的默认 target 是 `arm64-apple-macosx28.0`，而机器上最高 SDK 只到 27.0。用默认或 27.0 时，连 `import SwiftUI` 都解析不出 `App`/`Scene`（报 `cannot find type 'App' in scope`），还满屏 `unknown argument: '-target-arch-variant'`。实测唯一可用组合是 **`-sdk .../MacOSX26.5.sdk -target arm64-apple-macosx14.0`**。这不是「没装 Xcode」的问题，是这套 CLT 自带的版本错配；装 Xcode 只是顺便把这套 SDK 换掉。
2. **Sparkle 要用存根替换**。上游走 SPM 依赖 Sparkle 2.x（自动更新）。本地私有构建不需要更新，`macos/tools/no-xcode/SparkleStub.swift` 提供 5 个用到的符号（`SPUStandardUpdaterController` / `SPUUpdater` / `canCheckForUpdates` / `checkForUpdates` / `automaticallyChecksForUpdates`），静态链进 App。要发正式版时删掉它，换回官方 framework。
3. **`-Xlinker -undefined -Xlinker dynamic_lookup` 不能省**。`CGVirtualDisplayPrivate.h` 声明的私有类不在任何可链接框架里，必须留到运行时解析。

顺带把第 31 节悬着的验证补上了：**整工程 `swiftc -typecheck` 通过（RC=0）**，只剩上游自带的 Swift 6 `SendableClosureCaptures` 警告。这说明 31.2 那 9 处 hdc 接线（含 `ConnectionTarget` 三个 case 的 switch 穷尽性）类型层面是干净的，不是「等 Xcode 再看」。

### 33.2 真机跑通（自建 App，非官方 App）

```
[15:05:57.431] USB device attached: "HDC Device" (12d1:5000)
[15:05:57.606] hdc forward: 4VF0225722012322 tcp:60531 -> tcp:9000
[15:05:57.708] connection ready to 4VF0225722012322
[15:05:57.708] connection path to 4VF0225722012322: lo0 wired=false direct=false
[15:05:57.723] cursor channel ready: udp 127.0.0.1:9001
[15:05:57.823] hardware HEVC encoder: available
```

USB 插线 → 自动发现 `HDC Device` → 建 forward → 102 ms 连上 → 硬件 HEVC 编码器可用。**hdc 这条传输在真气跑的 App 里成立了**，不只是探针里成立。bundle id 用 `com.peetzweg.opensidecar.mac.debug`、日志落 `~/Library/Logs/OpenDisplay Dev/`，不会顶掉官方 `OpenDisplay.app` 的屏幕录制授权。

还差一步才能出画面：**屏幕录制授权**（系统设置 → 隐私与安全性 → 屏幕录制 → 勾 OpenDisplay Dev → 重启 App）。这是 macOS 对任何新签名二进制的硬要求，与 Xcode 无关。

### 33.3 跑起来才暴露的 bug：`parseForwards` 认不出真实格式

第一版 `Hdc.swift` 按「`tcp:9000 tcp:9000 [Forward]`」两列解析，实际 `hdc fport ls` 是**带序列号前缀**的：

```
4VF0225722012322    tcp:59697 tcp:9000    [Forward]
```

于是解析结果永远是空数组 → watcher 每 2 s 认为「这个设备还没有 forward」→ **每 2 秒新建一条**，10 秒堆出 10 条僵尸映射（`hdc fport ls` 实测 10 行）。改成「按空白切分后取 port 形状的字段」，重建后稳定在 **1 条**，12 秒内不再增长。

这个 bug 26.5 秒就能修，但它证明了一件事：**类型检查通过 ≠ 能用**。第 31 节那种「只 parse 过语法」的状态不能当作交付。

### 33.4 现有构建的已知缺口

| 缺口 | 影响 | 补法 |
|---|---|---|
| 无图标资源 | Dock/菜单栏没有自定义图标（用系统符号） | 装 `actool` 的前提就是 Xcode；或改用 `.icns` 手工塞进 bundle |
| Sparkle 存根 | 「检查更新」点了没反应 | 换官方 framework（SPM 或预编译包） |
| ad-hoc 签名 | 每次重新构建都要重新授屏幕录制 | 本地开发正常；正式版用 Developer ID + 公证 |
| 无调试器 | 只能看 `~/Library/Logs` 与 `lldb` 命令行 | 需要断点调试时再装 Xcode |

### 33.5 Intel 支持：官方支持，我们暂时不行

| 事实 | 结论 |
|---|---|
| 官方 `OpenDisplay.app` 是 **universal（x86_64 + arm64）**，`LSMinimumSystemVersion 14.0` | 上游**支持** Intel，这点和「官方不支持」的猜测相反 |
| 我们打包的 `hdc` 只有 **arm64**（这套 DevEco 的 SDK 无 x86_64 切片） | Intel Mac 上 HDC 路径不可用 |
| `hdcAvailable == false` 时 UI 已有提示 | Intel 用户不会崩，只是没有 USB，退 WiFi |

所以：**先 arm64**（用户环境一致、hdc 已验证）；Intel 以后再补——补法是从 Intel 版 DevEco 取 x86_64 的 `hdc`（或从 OpenHarmony 源码编），然后把两个切片 `lipo` 成 universal，`Hdc.executableURL()` 不用改。




## 三十四、不装 Xcode 的完整开发闭环（2026-12-10 15:22）

上一节证明了「能编能跑」，这一节把剩下四件被说成「只有 Xcode 能做」的事逐条做掉，
并划清「本地脚手架」和「要合回上游的东西」的边界。

### 34.1 单测：246 个全过，没用 XCTest

命令行工具链的 SDK 里**确实没有** `XCTest.framework`（`MacOSX26.5.sdk/System/Library/Frameworks`
下没有这个目录），所以 `import XCTest` 必然失败。做法是造一个**同名模块**顶上去：

- `tools/no-xcode/XCTestShim.swift` 编成模块名 `XCTest`，测试文件里的 `import XCTest` 就解析到它
- `tools/no-xcode/gen-tests.py` 静态扫 `MacTests/*.swift` 里的 `final class X: XCTestCase` 与
  `func testY()`，生成清单（真 XCTest 靠运行时反射，没有 XCTest 只能静态生成）
- `tools/no-xcode/TestRunner.swift` 按 类级 `setUp()` → `setUp()` → `setUpWithError()` → 测试 →
  `tearDownWithError()` 的顺序跑，抓 `XCTSkip` 记跳过

```bash
macos/tools/no-xcode/run-tests.sh              # 全部
macos/tools/no-xcode/run-tests.sh Encoder      # 只跑名字含 Encoder 的
```

实测：`✅ 通过 246 / 失败 0 / 跳过 0 —— 共 246 个，3.35s`（25 个测试类、20 个文件）。

三个必须知道的差异：

1. **要带 `-D DEBUG`**。`VideoEncoder` 的 `sessionForTesting` / `specificationsForTesting` 在
   `#if DEBUG` 里，不定义就找不到；上游 Xcode 的 Debug 配置本来就定义了。
2. **要带 `-enable-testing`**，并且把被测源码直接编进来（上游 test target 是 hostless，
   `TEST_HOST` 为空，源码是编进 bundle 的），所以这里不需要 `@testable import`。
3. **不是真 XCTest**：并行执行、`measure {}`、UI 测试、`XCTNSNotificationExpectation` 都没有。
   断言语义按 XCTest 写，但性能测量这类别指望。上游 CI 用真 XCTest，这里只做本地快筛。

### 34.2 图标：直接用上游素材，`iconutil` 只负责打包

`actool` 属于「素材目录编译」，确实在 Xcode 里。但 `.icns` 本身只是一个容器，
系统的 `iconutil` 就能打。**图标本身不画**，唯一来源是上游已经放进仓库的设计资源：

| 变体 | 素材目录 | 对应构建 |
|---|---|---|
| `AppIcon` | `macos/Mac/Assets.xcassets/AppIcon.appiconset/` | Release（彩色双屏笑脸） |
| `AppIcon-Dev` | `macos/Mac/Assets.xcassets/AppIcon-Dev.appiconset/` | Debug（灰度反色，Dock 里一眼区分） |

这个映射照抄上游 `project.yml`：`ASSETCATALOG_COMPILER_APPICON_NAME` 在 `Debug`
配置下被覆盖为 `AppIcon-Dev`，其余用 `AppIcon`，注释写的是
"Colour-inverted icon so the dev build is obvious in the Dock, cmd-tab and permission lists"。

```bash
macos/tools/no-xcode/make-icon.sh              # dev 构建：AppIcon-Dev（默认）
macos/tools/no-xcode/make-icon.sh --release    # 正式构建：AppIcon
macos/tools/no-xcode/make-icon.sh              # 产出 macos/build/Icon.icns（167 KB）
```

脚本按 `Contents.json` 的映射把 7 张官方 PNG 铺到 10 个 icns 槽位，再
`iconutil -c icns`。素材缺任何一张、或 `icon_1024.png` 不是 1024×1024，**直接失败退出**，
不会自己生成替代图标。`build.sh` 每次构建都重新跑一遍，再把 `Icon.icns` 塞进
`Contents/Resources/` 并写 `CFBundleIconFile=Icon` —— 这样 `build/` 里不可能残留
一张来源不明的旧图标。

> 曾经在这一步手绘过一个「显示器 + 手机」的通用图标，跟 OpenDisplay 的双屏笑脸毫无关系。
> 项目里本来就有官方素材，绕开它自造纯属多余，相关绘图代码已删除。


### 34.3 调试与性能：`lldb` + `sample` / `heap` / `leaks`，都在系统里

`lldb` 在 `/Library/Developer/CommandLineTools/usr/bin/lldb`，不需要 Xcode。
但直接 `lldb -p` 会失败：

```
error: attach failed: attach failed (Not allowed to attach to process...)
```

这是 **hardened runtime** 在拒 `task_for_pid`，跟缺 Xcode 无关。`build.sh` 现在会基于上游
entitlements 生成一份本地 `build/dev.entitlements` 并加上
`com.apple.security.get-task-allow = true`（只影响本地构建，上游 release 不加），
之后：

```bash
lldb -b -p $(pgrep -f "OpenDisplay Dev.app/Contents/MacOS/OpenDisplay") \
     -o "thread list" -o "detach" -o quit
```

采样和内存三件套全部实测可用，等价于 Instruments 的常用面板：

| 需求 | 命令 | 实测 |
|---|---|---|
| Time Profiler 式快照 | `sample <pid> 2` | 正常出调用栈 |
| 内存分布 | `heap <pid>` | 正常 |
| 泄漏 | `leaks <pid>` | 正常 |
| 卡顿/挂起 | `spindump <pid>` 或 `sample` | 系统自带 |

### 34.4 签名：本地自签，只为「不要每次重建都重新授权」

ad-hoc 签名（`codesign --sign -`）的 designated requirement 是 **cdhash**：

```
# ad-hoc
designated => cdhash H"17e4146605b4179c52e2ebf35ae90dc5b7eee639"
# 上游 Developer ID
designated => anchor apple generic and identifier "com.peetzweg.opensidecar.mac" and ...
```

cdhash 每次重建都变，所以 TCC 里「屏幕录制」的授权立刻作废 —— 这才是「勾了还是没画面 / 每次都要重勾」的根因。

`tools/no-xcode/setup-local-signing.sh` 用一个**独立的钥匙串文件**（`macos/.local-signing/`，
不是你登录钥匙串，也不存任何 App 凭据）生成自签证书，之后：

```bash
macos/tools/no-xcode/build.sh --stable-id
```

DR 变成 `identifier "com.peetzweg.opensidecar.mac.debug" and certificate leaf = H"417649d6..."`
—— 实测两次重建**完全一致**，屏幕录制授权得以保留。

两个关键细节，踩过才知道：

- **PKCS12 要 `-legacy`**。OpenSSL 3 默认的 MAC 算法 macOS 的 `security import` 不认，
  报 `MAC verification failed during PKCS12 import (wrong password?)`，跟密码无关。
- **自签证书不受信任，`find-identity -p codesigning` 会是 0 个**。这时直接用证书
  SHA-1 作为 `--sign` 的值 + `--keychain` 指定文件即可，**不需要**把钥匙串加进用户搜索列表
  （加了会污染 `security list-keychains`）。

本地默认仍是 ad-hoc；`--stable-id` 是可选项。切回 ad-hoc 会让那份授权失效，
清旧记录用 `tccutil reset ScreenCapture com.peetzweg.opensidecar.mac.debug`。

### 34.5 公证：本地开发不需要，这是分发问题不是开发问题

`notarization` 只在「把 App 发给别人下载」时才有意义 —— Gatekeeper 检查的是
**quarantine 属性**。本地构建出来的 bundle 没有这个属性，所以直接双击就能开。
`build.sh` 末尾还会 `xattr -cr` 兜一下。等真要分发时，签名和公证都必须是
**上游维护者的 Developer ID（FCL75KKM67）**，本地自签永远代替不了，也不该代替。

### 34.6 边界：什么进分支，什么留本地

`macos/` 是自己 `git clone` 下来的上游仓库，所以用 **`.git/info/exclude`**（只对这份 clone 生效、
永不提交）而不是改上游 `.gitignore`：

```
tools/no-xcode/
build/
.local-signing/
```

于是 `git status` 永远只显示真正的功能改动：

```
hdc-transport 分支：
 M Mac/OpenSidecarMacApp.swift   +166 −15
?? Mac/Hdc.swift                 +353
```

已提交到 `hdc-transport` 分支（`d4ee85a`），**`main` 仍停在 `85644ad`（= origin/main）**，
随时 `git fetch && git rebase origin/main` 干净重放。要提 PR 时：

```bash
cd macos
git fetch origin && git rebase origin/main
git push <你的 fork> hdc-transport
```

回并时会撞车的文件只有 `connect/disconnect/ConnectionTarget/DeviceEntry`
（#129 ADB、#131 同改这批），和本次改动面一致 —— 这也是为什么把改动收在这两个文件里，
而不是顺手去动 `project.yml`、图标、测试目录。

### 34.7 为什么不装 Xcode 也行：一句话

`swiftc`、`codesign`、`lldb`、`iconutil`、`sample`、`plutil`、`PlistBuddy` 全在系统或命令行工具链里。
Xcode 提供的是便利（IDE、actool、XCTest 运行时、Instruments UI），不是能力。

唯一必须注意的**坑**：本机 `swiftc` 来自 swiftly 装的 swift.org 工具链（6.3.3），
默认 target 是 `macosx28.0`，而系统 SDK 最高 27.0；且 `MacOSX27.0.sdk` / `MacOSX.sdk`
**是坏的**（`import SwiftUI` 解析不出 `App`/`Scene`，只会刷
`unknown argument: '-target-arch-variant'`）。更坑的是：**这个工具链报几十个 error 时退出码还是 0**。

所以 `tools/no-xcode/env.sh` 的 SDK 探测**不能看 `$?`**，必须抓输出里的 `error:`：

```sh
_out="$(swiftc -typecheck -swift-version 5 -sdk "$sdk" -target "$target" probe.swift 2>&1)"
[ $? -eq 0 ] || return 1
case "$_out" in *error:*) return 1 ;; esac
```

实测能干净解析 SwiftUI 的只有 `MacOSX26.5.sdk` 与 `MacOSX26.sdk`，脚本从高版本往下试、取第一个能用的。
## 三十五、打 DMG 安装包（2026-12-10 15:37）

### 35.1 一条命令

```bash
macos/tools/no-xcode/package-dmg.sh --build --stable-id
# 产物：macos/build/dmg/OpenDisplay-Dev-1.32.0-arm64.dmg（1.2 MB）
```

参数：`--build` 先重建、`--stable-id` 用本地自签身份（屏幕录制授权跨重建保留）、
`--open` 打完挂载、`--force` 覆盖同版本旧包。不带 `--force` 时同版本已存在会直接拒绝 ——
一个版本号只对应一份安装包，出问题才追得到是哪个构建。

### 35.2 布局不用 Finder 自动化，用 dmgbuild 直接写 .DS_Store

参考项目 `NetDiskMount` 是把 Finder 排好的 `.DS_Store` 存成快照复用；它注释里那句
「Finder automation needs a macOS TCC grant that no headless CI machine can ever obtain」
在这台机器上是实测成立的：

```
$ osascript -e 'tell application "Finder" to get name of startup disk'
execution error: … 发生权限违例。 (-10004)
```

所以这里换一条路：`dmgbuild`（pip 包）直接构造 `.DS_Store`，不碰 Finder、不要授权，
布局是确定性的。它装在 `tools/no-xcode/.venv`（首次运行自动创建），不进仓库。

窗口参数与 `macos/build/dmg-background.png` 严格对齐：

| 项 | 值 |
|---|---|
| 窗口 | `((140, 170), (640, 380))` |
| 背景图 | 640×380 px / 72 dpi（1:1，避免 Retina 上被放大一倍） |
| 图标 | 104 px，`OpenDisplay Dev.app` 在 (160,182)，`Applications` 在 (480,182) |
| 卷名 / 卷图标 | `OpenDisplay Dev` / 复用 `build/Icon.icns` |

背景图是现画的（`make-dmg-background.swift`，AppKit + `NSBezierPath`），不是设计稿：
标题、副标题、箭头、底注「arm64 · 本地开发构建」都按上面这套坐标算出来，改窗口尺寸不会错位。

挂载后逐项复核过：

```
DS_Store: OpenDisplay Dev.app -> (160, 182)   Applications -> (480, 182)
WindowBounds {{140,170},{640,380}}   iconSize 104   textSize 13
背景别名: 卷名 OpenDisplay Dev  → 解析成功
包内 App: cp 与 build/ 的可执行文件 sha256 完全一致；codesign --verify --strict 通过
```

### 35.3 验收：从 DMG 拷出来双击就能跑

```
[15:37:39.625] USB device attached: "HDC Device" (12d1:5000)
[15:37:39.681] hdc forward: reusing 4VF0225722012322 tcp:49546 from a previous run
[15:37:39.950] connection ready to 4VF0225722012322
```

`spctl` 会报 `source=no usable signature` —— 本地自签本来就不是 Developer ID，
**这不是问题**：DMG 没有 quarantine 属性，双击直接开。等要真分发给别人，
签名与公证必须归维护者的 Developer ID（FCL75KKM67），本地这套不代替、也不该代替。

### 35.4 打包过程中撞出来的两个真 bug（已修，进了 `hdc-transport`）

**① forward 会在设备上堆积。** 被 `pkill` 或被系统杀掉时 `stop()` 不会执行，hdc 的
forward 表里那条规则就留下了；下次启动又 bind 一个新端口，五次启动攒出五条，
每条都占着一个没人读的 loopback 监听。日志实证：

```
hdc forward: 49546 49895 50158 50832 52706（全部 -> tcp:9000）
```

修法：`fport ls` 解析保留 target key（否则只能知道「有一条 forward」，无法判断属不属于这台设备，
误复用会把发送端指到别的设备）；watcher 发现同 serial 同目标端口的残留就**复用最小端口那条、
其余删掉**。现在连开两次只有一条，且端口不变：

```
[15:34:42.965] hdc forward: reusing 4VF0225722012322 tcp:49546 from a previous run
[15:34:42.994] hdc forward: dropped leftover tcp:50158 / 50832 / 52706
```

**② `fport rm` 只给本地端口删不掉。** 实测：

```
$ hdc -t <serial> fport rm tcp:49895
[Fail]Remove forward ruler failed, ruler is not exist tcp:49895      ← 退出码仍是 0

$ hdc -t <serial> fport rm tcp:49895 tcp:9000
Remove forward ruler success, ruler:tcp:49895 tcp:9000
```

`Hdc.removeForward` 现在带两个端点，并且**只在实际成功后才记日志**（第一版用了 `try?`
再无条件打「dropped」，日志说删了、表里还留着，这种假日志比不写日志更费时间）。

新增 `MacTests/HdcTests.swift`（8 个用例）锁住 `fport ls` 带 key / 不带 key 两种形态、
多设备 key 不串、`[Empty]` 与 `[Fail]` 诊断行不入设备列表。全量 **254 个测试通过**。

### 35.5 为什么本地包比官方包小 1.2 MB（不是删了代码）

官方 `OpenDisplay.dmg` 2,462,139 字节，本地 `OpenDisplay-Dev-*.dmg` 1,283,584。逐项拆开：

| 项目 | 官方 v1.32.0 | 本地构建 | 差 |
|---|---|---|---|
| app 未压缩 | 5.0 MB | 3.2 MB | −1.8 MB |
| 主二进制 | 2,130,080 B（universal x86_64+arm64，已 strip） | 3,204,720 B（仅 arm64，未 strip） | **+1.1 MB** |
| `Contents/Frameworks/Sparkle.framework` | 2.7 MB（含 `Autoupdate.app` / `Updater.app` / `XPCServices`，2.10.1） | 无 | **−2.7 MB** |
| 图标资源 | `AppIcon.icns` 23K + `Assets.car` 141K（actool 编译优化） | `Icon.icns` 167K（iconutil 直接封装） | 基本持平 |
| `embedded.provisionprofile` | 16K | 无 | −16K |
| DMG（UDZO） | 2.46 MB，压缩比 0.371 | 1.28 MB，压缩比 0.287 | −1.18 MB |

**源码一行没少**：上游 `project.yml` 里 Mac target 的 `sources` 是 `Mac` + `Shared`，共 27 个
Swift 文件；本地构建编了 28 个，多出来的是 `hdc-transport` 分支新增的 `Hdc.swift`。

差额来自三处，都不是业务代码：

1. **Sparkle 框架整块不在**（主因，压缩后约 1.0 MB）。它不是代码，是 SPM 依赖的预编译
   framework；不装 Xcode 就没有 SPM 解析，`SparkleStub.swift` 以同名模块顶替。代价是
   「检查更新」是空实现，`Info.plist` 也没有 `SUFeedURL` / `SUPublicEDKey` /
   `SUEnableAutomaticChecks`。
2. **主二进制反而更大**：官方 universal 双架构合计 2.13 MB 且 strip 过；本地单 arm64 但
   保留全部符号（`nm -a` 12,150 条）。实测 `strip -x` 后 3,204,720 → 2,081,952。
3. **图标封装方式不同**：`actool` 会把素材编成 `Assets.car` + 优化过的 icns，`iconutil`
   只是把 PNG 塞进 icns 容器，所以单文件 167K vs 官方 164K 合计——总量打平，不算差异。

现状是**有意保留**：本地私有构建不做自动更新（也避免 dev 版被官方 appcast 更新成正式版），
所以不内嵌 Sparkle。要补齐时不需要 Xcode——Sparkle release 里有预编译 framework，
解压进 `Contents/Frameworks`、编译加 `-F` 与 `@rpath`、连带签名即可，包会回到 2.3 MB 左右。
要发正式版时这一块必须换回真 framework，见 34.3 的存根说明。

## 三十六、插线自动连接：官方怎么做的，我们缺什么（2026-12-10 16:07）

目标场景：Mac mini 当主机、没有主屏幕，手机/平板当唯一显示。用户主动打开移动端到主界面，
**插上线就该自己连上，一次点击都不能有**。

### 36.1 官方（macOS + iOS）的自动连接边界

读 `Mac/OpenSidecarMacApp.swift` 的连接策略，官方是「双方 app 都开着的前提下自动」：

| 场景 | 行为 | 位置 |
|---|---|---|
| USB 插上（usbmuxd） | 直接拨号，不等点击 | `autoConnect()` :523 / :540 |
| 插线时正在 WiFi 串流 | 自动迁到 USB，虚拟显示器不重建、画面不闪 | `upgradeToUSB` :641 |
| 拔线 | 自动回落到该设备的 WiFi 服务 | `failover` :655 |
| WiFi | 只在启动后 2–12 秒窗口内重连「记住的设备」，窗口外一律手动 | :300 / :309 |
| Android AOA | 首次必须手动点一次（拨号会切 USB 模式并打开 app），之后自动 | `connectsOnAttach` :579 |
| 用户点过 Disconnect | 写入 `usbDisabled`，以后不再自动连 | :277 |

官方**没有**做的两件事：开机自启（全仓无 `SMAppService`/`LaunchItem`/`launchd`），以及
「iOS app 没开时被 Mac 拉起」——只有 Android AOA 拨号能打开接收端（:323-327 注释写明）。

### 36.2 我们这边本来就有的

- 移动端打开即注册 mDNS 并监听 9000（`harmony/.../Index.ets` 的 `autoStart`）
- Mac 端 hdc watcher 每 2 秒轮询，设备 `Connected` 即建 forward 并拨号（`Hdc.swift`）

实测（16:07:55）：App 启动 → `.604` 开始拨号 → `.607` 已连接（**3 毫秒**）→ `56.043` 虚拟显示器
建好 → `56.703` 开始推流。两端都开着、线插着，零点击。

### 36.3 两个会让无屏机器「永远连不上」的真 bug（已修，进了 `hdc-transport`）

**① opt-out 被持久化。** `disconnect()` 把 `hdc:<serial>` 写进 `usbDisabled`（UserDefaults），
下次启动照样不自动连。有屏用户点一下就能恢复，**无屏机器永远点不到**，只能去插显示器。
修法：hdc 单独用内存态 `hdcOptOut`，重启即清空；usbmux/AOA 的持久化语义不变。

**② 拔线后 session 不结束。** hdc 的连接跑在 loopback forward 上，设备消失后 hdc server 可能仍
占着那个本地端口；而发送端 5 秒静默只会「保留 display」而不断开（`MacSender` 的 liveness 是容忍
接收端后台/卡顿的，这个语义不能动）。于是 session 可能假装还活着，插回时
`activeSession(coveringHDC:)` 命中「已有会话」，`autoConnect` 直接跳过 —— 表现就是**插回去再也不连，
只能重启 App**。

这里要修正一处早期的判断：当初以为真拔线**一定不会** RST，实测不是这样（见 36.5，拔线 3 秒后
就收到 `Connection reset by peer`）。真拔线通常会 RST，session 于是走「retry 10 s」那条路；
`HdcPresence` 是兜底，覆盖 RST 不到达的情况（hdc server 缓存了 forward、设备只是从 list 里消失
却仍占着端口）。两者不冲突：RST 先到就由重连逻辑接管，RST 不来就由 presence 判死。

修法：新增 `HdcPresence`（`Hdc.swift`），watcher 每次轮询喂一次 ready 集合，**连续两次缺席**
（约 4 秒）才判定拔出——单次缺席可能是 `hdc kill` 后 server 重启，误判会让流白断一次。
判定拔出即 `end(session)`，插回时 `autoConnect` 自然重建。

单测 6 例（`MacTests/HdcTests.swift`）：单次缺席不算、两次判死、消失后恢复清零、同一次拔出只报一次、
多设备互不影响、阈值生效。全量 **260 个测试通过**。

### 36.4 开机自启

`macos/tools/no-xcode/install-autostart.sh` 写一个 `LaunchAgent`
（`~/Library/LaunchAgents/com.peetzweg.opensidecar.mac.debug.autostart.plist`），登录即启动，
`KeepAlive = SuccessfulExit:false` 只做崩溃拉起（用户点 Quit 不再打扰）。

不用 `SMAppService` 的原因：它注册后 macOS 13+ 会把开关放到「系统设置 → 登录项」等用户确认，
**无屏机器没人能点**；LaunchAgent 由 launchd 直接接管，写文件即生效。

```bash
macos/tools/no-xcode/install-autostart.sh            # 安装
macos/tools/no-xcode/install-autostart.sh --status   # 查状态
macos/tools/no-xcode/install-autostart.sh --uninstall
```

App 路径优先 `/Applications/OpenDisplay Dev.app`（DMG 装出来的位置），找不到才用 `build/` 下的。

### 36.5 拔插实测（真机，16:08:50 拔、16:08:53 插回）

这次是人工拔线，不借助 `hdc kill`，所以能验证真实链路：

```
16:08:50.071  connection failed: POSIXErrorCode(rawValue: 54): Connection reset by peer
16:08:50.074  status: Connection lost — retrying for 10s…
16:08:51.076  status: Waiting for receiver at 4VF0225722012322…
16:08:53.217  USB device attached: "HDC Device" (12d1:5000)
16:08:53.567  hdc device 4VF0225722012322 gone — ending session hdc:4VF0225722012322
16:08:57.682  hdc forward: 4VF0225722012322 tcp:58222 -> tcp:9000
16:08:57.694  connection ready to 4VF0225722012322
16:08:58.089  virtual display created: id=43 1424x638pt @2x
16:08:59.269  status: Extending to HarmonyOS (2848×1276)
```

三点值得记下来：

1. **真拔线会 RST**（`.071`），所以「拔了就假装连着」那个假设只在部分路径成立。`HdcPresence`
   的价值因此从「主修复」降为「兜底」，但仍是必需的：没有它，一旦 RST 不到达就退化成必须重启。
2. **`ending session` 确实必要**（`.567`）。它在插回的同一秒判死旧的，`autoConnect` 才可能在
   4.5 秒后干净重建 forward —— 否则命中的是「已有会话」。
3. **断开到恢复推流约 9 秒**，其中约 4 秒是 `HdcPresence` 的两轮判定。若想更快，只能把轮询从
   2 s 调到 1 s，代价是 `hdc list targets` 调用翻倍（每次约 8 ms，可接受但没必要）。

已知限制：`cursor channel: no ack after 3s — staying on TCP`。光标通道走 UDP 9001，而
`hdc fport` 只转发 TCP，所以 hdc 路径上光标回落到 TCP 通道 —— 功能正常，只是没走那条优化路径。


## 三十七、本地化：中/韩/日，跟随系统语言（2026-12-10 16:49）

上游 v1.32.0 **完全没有本地化基础设施**：全仓 0 个 `.lproj`、0 个 `.xcstrings`、0 处
`NSLocalizedString`，界面文案全是硬编码英文。所以这是一次从零加的能力，不是补翻译。

### 37.1 不需要改 Xcode，也不需要 String Catalog

SwiftUI 的 `Text("Devices")` / `Button("Connect")` / `Section("Devices")` / `.help("…")`
接受的是 `LocalizedStringKey`，运行时查的就是
`Contents/Resources/<lang>.lproj/Localizable.strings`。`.lproj` 本身就是运行时格式，
不存在"必须用 actool 编译"这回事——那是 Xcode 的 String Catalog（`.xcstrings`）才需要的。

所以：**字面量一条代码都不用改**，只要把 `.lproj` 放进 bundle。这一点用离屏渲染实测过
（见 37.4）。

### 37.2 但有两类文案必须改代码

**① `Text(someString)` 不本地化。** 只有 `Text(LocalizedStringKey)` 查表，
`Text(String)` 是原样显示。所以这些地方的查找必须写在来源处：

| 位置 | 处理 |
|---|---|
| `StreamQuality.label` / `.explanation` | `String(localized:)` |
| `AppPresentation.label` | 同上 |
| `DisplaySize.title` | 同上 |
| `DesktopPlan.caption`（"Looks like …"） | `String(format: String(localized:))` |
| `permissionRow(title:help:)` 的实参 | 调用处 `String(localized:)` |
| `MacSender` 的 16 处状态文案 | `String(localized:)` |
| `SelectionError.errorDescription` | 同上 |

**② 状态灯判色不能靠英文前缀。** 原来 `statusColor` 是：

```swift
if session.status.hasPrefix("Extending") || session.status.hasPrefix("Connected") { .green }
if session.status.hasPrefix("Failed") { .red }
```

文案一翻译，`hasPrefix` 全部不匹配，**每个会话的灯都会变成橙色**——而且不报错，
不崩，只是安静地错。修法是加一个与文案解耦的语义标记 `SessionPhase`
（`info/connected/extending/mirroring/failed`），由 `MacSender.onStatus` 一起上报
（签名从 `(String) -> Void` 变成 `(String, SessionPhase) -> Void`），灯只看 `phase`。
`isLive` 覆盖 connected/extending/mirroring 三态。

另外状态栏的"1 device connected"用两条 key 处理单复数（中文/日/韩无复数，两条译文相同），
不引入 `.stringsdict`——那还得单独维护一套 XML。

### 37.3 语言资源与声明

```
Mac/Resources/
  zh-Hans.lproj/{Localizable.strings, InfoPlist.strings}
  ko.lproj/     {同左}
  ja.lproj/     {同左}
```

- **英文不建 `.lproj`**：key 就是英文原文，查不到自然回退，少一份要同步维护的空表。
- `texts` 三条：86 条界面/状态文案，key 一律用英文原文，占位符用 `%@`（设备名/尺寸）
  与 `%lld`（计数）。`InfoPlist.strings` 单独一条，本地化系统权限弹窗的
  `NSLocalNetworkUsageDescription`。
- `build.sh` 在组装 bundle 阶段把 `Mac/Resources/*.lproj` 整体拷进
  `Contents/Resources/`，并在 `Info.plist` 写死：

```xml
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key>
<array><string>en</string><string>zh-Hans</string><string>ko</string><string>ja</string></array>
```

**跟随系统是自动的**：系统按用户首选语言列表逐项匹配，App 内没有语言开关，也不需要。

### 37.4 验证：离屏渲染，四语实测

没有屏幕录制权限的环境里截不了图，所以用 `ImageRenderer` 把同一段 SwiftUI 视图离屏渲染
成 PNG，按 `-AppleLanguages` 逐语言出图比对。结论：

| 传入语言 | 结果 |
|---|---|
| 系统默认（`AppleLanguages = (zh-CN)`） | 中文，与 `zh-Hans` 样本**逐字节相同**（sha256 `a461ff6c…`） |
| `zh-Hans` | 中文正确，含长句与占位符替换 |
| `ko` | 韩文正确 |
| `ja` | 日文正确 |
| `en` | 英文原文，无 `%@` 残留、无空行 |

系统语言是 `zh-CN` 而目录叫 `zh-Hans`，**macOS 的语言匹配会自动规范化**——这条最容易翻车，
所以专门用系统默认语言跑了一次而不是只测 `-AppleLanguages zh-Hans`。

覆盖完整性用脚本比对：源码里 83 个 key 对三份表 **零缺失**；三份表 key 集合完全相同，
占位符（`%@`/`%lld`）逐条与 key 对齐。

`260` 个测试全过，新包 `eb7db10a…d41ca27`（1.2 MB）。

### 37.5 术语选择

与 macOS 系统设置对齐，不自己造词：屏幕录制 / 辅助功能 / 本地网络 / 系统设置 / 程序坞；
韩文 화면 기록 / 손쉬운 사용 / 로컬 네트워크；日文 画面収録 / アクセシビリティ /
ローカルネットワーク。显示尺寸沿用显示器设置的说法（更大文字 / 默认 / 更多空间 / 原生）。

品牌名 `OpenDisplay` 与设备名、`HarmonyOS` 等专有名词不译。

## 三十八、设备重挂、opt-out 生命周期与设备名（2026-12-10 17:46）

一次真机操作暴露了三个各自独立的问题，都发生在「手机端改名」这个动作之后。

### 38.1 forward 被重建时，旧 session 不会结束

hdc 在设备重新枚举（改名、USB reset、hdc server 重启）时会重建 forward，**本地端口换一个**。
但整个过程 `hdc list targets` 一直报 `Connected`，所以 `HdcPresence` 一次都不会触发——它看的是
`Connected && localPort != nil`，而 `localPort` 在重建后立刻又有值了。

后果是：session 的 MacSender 还指向旧端口，那个端口的监听已经没了，socket 也没收到 RST
（不是拔线，是服务端换了转发目标），于是**推流看起来正常、实际发给了空气**，而且永远不会恢复。

修法：`hdcPorts` 记录每个 serial 上次的本地端口，**端口变了就结束该设备的 session**。
这是重新枚举留下的唯一信号，比任何状态字段都可靠。

### 38.2 `hdcOptOut` 在一次运行内是永久的

上一轮把它从 UserDefaults 挪到内存，解决了「重启后仍被拉黑」，但没解决「本次运行内被拉黑」：
只有手动点「连接」才会清。无屏机器上没人点得到，插拔也不管用。
现在设备消失时（`HdcPresence` 判定拔出）一并清掉——**拔出再插入视为一次新的接入**。
留着线不动时点「断开」仍然有效，那是按钮本身的语义。

### 38.3 列表显示的是序列号，因为三层回退全落空

设备行的名字来源是：

```
mDNS 服务名  →  hello.device（接收端上报的名字）  →  HdcDevice.name
```

前两项都要「已经发现或已经连上」才有。未连接时两项皆空，而 `HdcDevice.name` 原本就是序列号，
于是列表里是 `4VF0225722012322`——这也解释了为什么「连上之后名字才对」：
状态栏那句「正在扩展到 HuaweiPura80Pro」来自 `hello.device`。

现在 `HdcDevice.name` 改为读 `hdc -t <serial> shell param get const.product.name`，
得到 `HUAWEI Pura 80 Pro`，按 serial 缓存一次（多一个进程，只读一次）。

**用户自己在设置里改的设备名拿不到**，这一点实测确认：

| 参数 | 结果 |
|---|---|
| `const.product.name` | `HUAWEI Pura 80 Pro`（机型名，可用） |
| `const.product.model` | `LMR-AL00` |
| `const.settings.device_name` | `fail! errNum is:1002` |
| `persist.sys.device.name` | `fail! errNum is:1002` |
| `const.product.devicename` | `fail! errNum is:106` |

所以未连接时最多显示机型名；用户在接收端 App 里设的名字（`hello.device`）要等握手后才出现。

### 38.4 自动连接的每次跳过都要留痕

原来 `autoConnect` 的 hdc 分支是一个带 `where` 条件的 `for`，跳过时无任何输出——
「没连上」和「轮询了但被拒绝」在日志里长得一模一样，只能靠猜。

改成逐条 `continue` 并记录原因（`hdcOptOut` / 被哪个 session 覆盖 / 其 deviceID 与 live 状态），
且**同一原因只打一次**，否则 2 秒一轮会把日志刷满：

```
hdc 4VF0225722012322: not auto-connecting — session hdc:4VF0225722012322
  already covers it (deviceID 6e4ff62d…, failed=false, live=true)
```

实测：重启后 3 ms 连上，虚拟显示器 0.5 s 建好，1.4 s 开始推流。

### 38.5 名字：为什么 iOS 随时是对的，hdc 不是

iOS 那条路径可以**随时问名字**。`Mac/Usbmux.swift:104` 的 `deviceName(deviceID:)`
经 usbmuxd 连到设备上的 lockdownd，发 `GetValue(DeviceName)`；而 usbmuxd 的 Listen
事件会在每次 attach 时触发重读。iOS 改名会让设备重新枚举 USB → 触发 attach → 立刻读到新名字。
所以 iOS 不需要缓存，它每次都问。

hdc 没有等价接口。用户在接收端 App 里设的名字（`ReceiverSession.deviceName`，默认
`'HarmonyOS'`）只存在 App 自己的配置里，只能靠 `hello.device` 带出来。于是「改名之后、
下次握手之前」这段时间里，Mac 端**没有任何来源**能知道新名字——而这恰恰是用户会去看列表的时刻。

**按「显示最后一次成功的名字」补齐**：`lastNameByHDCSerial` 持久化到 UserDefaults，
由 `hello` 写入。设备行回退链变成：

```
当前会话的 hello.device → Bonjour 服务名 → 上次上报的名字 → 机型名 → 序列号
```

`hello.device` 排在最前是有意的：正在连接的这台设备是最新事实的唯一权威，
Bonjour 记录可能还是改名前的旧名（mDNS 重新注册有延迟）。这样改名在**下一次握手**
就落到界面上，而不是等 mDNS 追上来。

行为：

| 状态 | 显示 |
|---|---|
| 已连接 | 当前 `hello.device`（改名后下一次握手即更新） |
| 改过名、当前未连接 | **上次成功握手时报的名字** |
| 从未连过 | 机型名 `HUAWEI Pura 80 Pro` |
| 机型名也读不到 | 序列号 |

顺序抽成 `Hdc.displayName(...)`，两个单测覆盖完整改名路径：旧名下连接 → 改名并断开 →
以新名重连。

### 38.6 身份只认 install id，名字从不参与判断

名字是给人看的，不是给机器判断的。这条规则之前被破坏了两次，症状就是「改个名，
设备连不上了」。

**先看事实。** 在这台设备（`4VF0225722012322`）上实测：

| 查询 | 结果 |
|---|---|
| `hdc list targets -v` 的第一列 | `4VF0225722012322` |
| `param get const.product.serial` | `fail! errNum is: 106` |
| `param get const.settings.device_name` | `fail! errNum is: 1002` |
| `param get persist.sys.device.name` | `fail! errNum is: 1002` |
| `param get const.product.name` | `HUAWEI Pura 80 Pro` |

用户自定义的名字在系统里根本读不到，hdc 的 connect key 也不由它生成——它来自 USB
层的设备序列号。改名之后 67 分钟里，日志中的 key 一直是同一个字符串，一次没变。
所以「同一个 serial 就是同一台设备」不仅成立，而且是**唯一**能成立的判据：
机型名同型号两台手机完全相同，服务名是用户随手改的字符串。

**之前错在哪。** 两处拿名字当身份：

```swift
// 旧代码：同型号的两台手机必然被认成一台
if let name = serviceName(of: result), name == device.name { return true }

// 旧代码：改名后 WiFi 会话不再"覆盖"这台 hdc 设备，于是重复拨号
return serviceName(of: result) == device.name
```

`device.name` 是机型名（`HUAWEI Pura 80 Pro`），`serviceName` 是转发后的服务名
（`HuaweiPura80Pro`，空格被替换）——两者**永远不相等**，所以第二处在真实设备上从来
没生效过，等于每次都在说「这台 hdc 设备没被任何会话覆盖」。

**现在只有一个判据**，抽成可单测的纯函数：

```swift
Hdc.sameHardware(installID: installIDByHDCSerial[serial],
                 advertisedID: txtID(of: result))
```

- 两个 install id 相等 → 同一台设备。
- 任一侧为空（从没握过手，或老版本接收端没有 TXT 记录）→ **不合并**，宁可多一行。
  多一行是诚实的，合并错了不是。

**会话 ID 也统一到 install id（38.8）。** 上面这段只解决了「怎么判断是同一台」，
会话本身仍按传输命名（`hdc:<serial>` / `wifi:<服务名>`），所以同一台手机换条通道就是
另一个会话。见下一节。

iOS 侧同理：`udid` 是身份，`device.name` 只用来跟老接收端的 Bonjour 服务名兜底匹配。

### 38.8 会话 ID 必须是设备 ID：`d:<installID>`

> 「同一个设备，USB 和 WiFi 的 id 现在都认的是
> `6e4ff62d-18a5-4151-959c-8ca117a439b9`，那你的 hdc 会话 id 为何是
> `4VF0225722012322`？为什么不统一？」

原因是一段历史，不是设计：会话是在**拨号那一刻**建的，而那一刻每种传输只能吐出一个
字符串——`hdc list targets` 给 serial，Bonjour 给服务名。install id 要等握手（`hello`）
或读 TXT 记录才知道，所以键就跟着传输走了。三个症状全部来源于此：

| 症状 | 原因 |
|---|---|
| 同一台手机两条会话记录 | 键不同，`session(for:)` 认为它们是两台 |
| 拔线重连后窗口位置丢 | 会话结束再新建，新键 → 新显示器序列号 |
| 改名后「不认识这台设备」 | 键里含服务名 |

换谁当键？名字不行（改名就变，同型号还能重名）；serial 也不行——**WiFi 通道拿不到**：

```
$ dns-sd -L HuaweiPura80Pro _opensidecar._tcp local
  ... can be reached at localhost3160774077.local.:9000 (interface 15)
  id=6e4ff62d-18a5-4151-959c-8ca117a439b9 pv=3     ← 只有 id，没有 serial
```

hdc 侧反过来读不到名字（38.6 的表）。两边唯一都有的，就是 install id。所以键是
`d:<installID>`：

```
hdc 会话   → d:6e4ff62d-18a5-4151-959c-8ca117a439b9
WiFi 会话  → d:6e4ff62d-18a5-4151-959c-8ca117a439b9   ← 同一串
```

**第一次连接怎么办。** 从未连过的设备没有任何缓存，只能先用传输串当占位符
（`hdc:4VF0225722012322`）。`hello` 一到，`DeviceKey.adopted` 把它换成规范键，
显示器、socket、列表行都不动，只换标识字符串。以下情形保持占位符不动：

- id 为空或全空白；
- 已经是规范键（改名不会触发任何 rekey）；
- 另一个活会话已经占着这个键——那说明硬件重复了两行，交给 `dedupeSessions` 先合并，
  两个对象同一个键会让其中一个查不到。

命名上分成两层，避免再混：

```swift
session.key           // 设备身份，跨传输不变，所有判断都用它
session.transportKey  // 传输身份，只回答「这条通道能不能用」
```

`usbDisabled` / `hdcOptOut` 这类「别再自动连这根线」的开关仍然按传输记；`wifiOptOut`、
`wifiRemembered`、屏幕位置这些按设备记。`disconnect` 两边都写，`connect` 两边都清。

实测（`session d:6e4ff62d-… — display identity hdc:4VF0225722012322`）：重启四次，
显示器序列号恒为 `1202088664`，位置恒为 `(-1424, 0)`；hdc 与 WiFi 两个会话共用同一条
记录，`wifiRemembered` 里也从服务名迁到了 `d:6e4ff62d-…`。


### 38.7 传输切换：拔线不停、布局不动、重开自连

iOS 上实测出来的那条链，是这部分的设计目标：

1. 线插着且 WiFi 通 → 自动走 USB。
2. 线被拔掉 → 立刻切 WiFi，**同一个会话**继续跑，屏幕还挂在原来的位置。
3. 手机上杀掉接收端再打开 → 也自动连回来（这时走 WiFi）。

鸿蒙这边原来三步全断，三处原因各不一样。

**第一步：hdc 没有 attach/detach 回调。** `HdcDeviceWatcher` 每 2 秒跑一次
`hdc list targets`，`HdcPresence` 要连续两次缺poll才判定设备消失——这是为了扛住
`hdc kill` 那类一次性空列表。但拔线时 WiFi 就在广播，等 4 秒没有任何意义。现在：

```
第一次缺席 → 立刻尝试 failover 到 WiFi（2 秒内）
第二次缺席 → 仍然找不到 WiFi 才结束会话（4 秒）
```

`failoverToWiFi` 走的是 `switchTransport`，和 iOS 拔线那条路径完全同一个函数。

**第二步：会话 identity 跟着传输跑，布局就跟着丢。** `switchTransport` 只换 socket，
虚拟显示器、它的位置、采集管线都留着——所以只要**会话还是原来那个**，布局天然不变。
真正丢布局的是「会话被结束、重新建了一个」：

- hdc 会话的 id 是 `hdc:4VF0225722012322`，WiFi 会话的 id 是 `wifi:HuaweiPura80Pro`，
  `displaySerial` 由 id 哈希而来，两个不同的哈希就是两块新显示器，macOS 只好重新排。
  现在会话 id 也统一成 `d:<installID>`（38.8），这条隐患从根上去掉了。

修法是让**布局身份的键跟着设备而不是传输**（`Hdc.displayIdentityKey`）：

| 看到它的方式 | 键 |
|---|---|
| hdc | `hdc:<serial>` |
| WiFi，TXT id 能反查出 serial | `hdc:<serial>`（同一个键） |
| WiFi，从没在 hdc 上见过 | `wifi:<服务名>` |

反查用的是 `installIDByHDCSerial`（serial → install id，本来就有）。
实测这台设备：`4VF0225722012322 = 6e4ff62d-18a5-4151-959c-8ca117a439b9`，
所以 WiFi 行拿到的是 `hdc:4VF0225722012322`，与线缆会话逐字节相同。

**第三步：WiFi 自动连只在开机 12 秒内有效。** 无屏 Mac 先开机、手机几分钟后才打开，
这个窗口早就过了，于是永远等一个人来点连接。现在改成「认得的设备，什么时候出现就什么时候连」：

```swift
// 认识的判据是 install id，不是名字：
//   在这个 Mac 上串流过的 WiFi 服务（wifiRemembered）
//   或者 install id 出现在 installIDByUDID / installIDByHDCSerial 的值里
private func isKnownDevice(_ result: NWBrowser.Result) -> Bool
```

`wifiAutoConnectArmed` / `wifiAutoConnectDeadline` 随之删除——它们存在的理由（"窗口外的
设备是用户临时凑近的，不该抢"）已经不成立：能进来的都是有过交情的设备。

手动断开必须仍然有效，否则这条规则会把手动断开的手机会立刻拉回来。所以新增
`wifiOptOut`（持久化，键是 install id），`disconnect()` 一律写入，用户点连接时清除。
用 install id 而不是服务名，是因为服务名会被改名改掉，opt-out 会跟着失效。

**反向也要通。** 线插回来时，`autoConnect` 的 hdc 循环找到「同一 install id 的 WiFi 会话」
就调 `upgradeToHDC` 把它挪回线缆，规则与 iOS 的 `upgradeToUSB` 对称。为了让「WiFi 会话
后来才上的线」也能被下一次拔线找到，`DeviceSession.homeHDCSerial` 记录归属的 serial——
`target` 是会话创建时的身份，不能用来承载迁移。

**手机端不需要改。** 这套流程只依赖两件已经存在的事：

1. 接收端在 WiFi 广播的 TXT 里带 `id=<install id>`（日志实测 `id=6e4ff62d-…`，与 `hello.id` 相同）。
2. 插着 USB 时 WiFi 广播照样在（接收端同时监听，不是二选一）。

**怎么验证：**

| 动作 | 期望日志 |
|---|---|
| 拔线 | `hdc 4VF0225722012322 left the wire for hdc:… — failing over to WiFi`，**没有** `session … stopped`，画面不断 |
| 插回 | `hdc 4VF0225722012322 back on the wire for … — migrating to hdc` |
| 杀掉手机 App 再打开 | `status[wifi:…]: 已连接到 …`，无需点击 |
| 任何一次重连后 | 系统设置 → 显示器 里，OpenDisplay 屏仍在原来的位置 |

**一个环境坑，修好了但要知道。** `preferNoProxies` 对 Bonjour 端点无效。实测：
```
connection path to HuaweiPura80Pro: en1 remote=192.168.10.100%en1:9000   ← 正常
connection path to HuaweiPura80Pro: lo0 remote=127.0.0.1:1080            ← 被代理劫持
```

同一台手机、同一个服务，解析出来是 `192.168.10.100`，拨过去却落在本机 1080 端口。
代理连不到设备，5 秒 watchdog 就断——表现就是「WiFi 时好时坏」，而 WiFi 正是拔线后唯一的
退路。现在 `.service` 端点直接禁掉 loopback 接口（`prohibitedInterfaceTypes = [.loopback]`），
hdc 的转发是 `127.0.0.1`，不走这条规则，互不影响。

顺带把 `connection path` 日志加上 `remote=`：`availableInterfaces` 在路径刚 ready 时会给
出 `lo0` 这种误导性结果，判断有没有走代理只能看解析后的远端地址。

### 38.9 拔掉的线不等于有线：`ready` 必须参与判断

拔线实测（`18:58:18.396 → 18:58:19.518`，共 1.1 秒）通过了，但紧接着重开 App 时
**一台设备都连不上**，日志里只有 Bonjour 发现，没有任何会话。

hdc 不会因为拔线就忘掉设备：

```
$ hdc list targets -v
4VF0225722012322    USB    Offline    localhost    hdc

$ hdc fport ls
[Empty]
```

它仍是 `Offline` 且还带同一个 serial，`cabled()` 只看 serial，于是判为「有线会接手」→
WiFi 拨号被跳过；而 hdc 循环又要求 `ready` → 也不连。**两条通道都看得见，一条都不连。**

修法是把判断抽成纯函数，把「有没有可用的目标」写进签名：

```swift
Hdc.cableOwnsDial(ready:hasForward:optedOut:)   // ready && hasForward && !optedOut
```

WiFi 循环也补上了跳过原因（`wifiSkipNote`，同因只记一次）。之前这段是静默 `continue`，
和 38.4 里 hdc 侧犯的是同一个错：什么都没发生，也什么都没说。

**一条通用教训**：任何「另一个通道会处理这件事」的判断，必须同时确认那个通道**当下**
可用。两个守卫各自都认为自己不用动，就是谁都不动。


## 三十九、「休眠中」的绿点为什么会一直亮着：重连必须有预算（2026-12-10 22:53）

用户出去吃饭回来，手机 WiFi 在线、App 也打开了，Mac 列表里设备显示「在线 / 休眠中」，
点还是绿的，但屏幕始终没连上。日志里从 19:23 到 22:47 每秒一次
`connection waiting: Connection reset by peer — will retry`，约一万行。

### 39.1 两件独立的事叠在一起

**① 假休眠。** 19:23:48 手机发过一次 `sleeping`，控制器结束旧会话、建了一个
`awaitingWake: true` 的替代会话。这个新会话**从没握手成功**（手机之后打开的是 WiFi
接收端，但拨号一直被 RST），所以 `awaitingWake` 永远是 true，文案永远是「已休眠 ——
唤醒后会自动重连…」。用户看到的是一个没有终点的承诺。

**② 无超时的重拨。** `MacSender` 原来只有 `everConnected == true` 的会话才有 10 秒
断线宽限；从没连上过的会话会每秒重拨，没有上限。`scheduleReconnect()` 和 watchdog 里
两处检查都带 `everConnected` 守卫，所以静默的 `.preparing` 拨号也没人收尾。

**③ 还有一个 opt-out。** 用户此前点过「断开 WiFi 设备」，持久化的 `wifiOptOut` 里存着
`d:6e4ff62d-…`。这是有意的语义：手动断开就不再自动连，直到用户手动点连接。清掉这条后
实测 114 毫秒就连上、完成握手、开始推流；恢复后不再自动连。所以「休眠中」和「连不上」
其实是两个原因，前者是 bug，后者是用户自己的设置。

### 39.2 修复

`Mac/RetryBudget.swift` 给每种会话一个明确期限：

| 会话类型 | 预算 | 说明 |
|---|---|---|
| 曾经推过流 | 10 秒 | 沿用原有断线宽限，不变 |
| `sleeping` 后的等唤醒会话 | 10 分钟 | 锁屏是暂时的，但不能没有尽头 |
| 发现过、从未握手成功 | 60 秒 | 给接收端启动的时间，够了就结束 |

握手成功即清零 `firstDialAt`。`scheduleReconnect()` 与 watchdog 都检查这个预算——
前者覆盖状态变化，后者覆盖卡在 `.preparing` 从不改变状态的拨号。到期后按正常「设备消失」
结束会话，设备下一次 Bonjour 广播会作为全新会话重连，不写任何 opt-out，不需要点击。

### 39.3 官方 iOS/macOS 的重连有效期（用户问的对照）

读官方初始提交（`Mac/OpenSidecarMacApp.swift`）：

| 场景 | 官方行为 | 有效期 |
|---|---|---|
| WiFi 自动重连 | `wifiAutoConnectArmed` + `wifiAutoConnectDeadline` | **启动后第 2–12 秒**，共 10 秒窗口 |
| USB 插上 | 直接拨，无窗口 | 无期限，插着就试 |
| 断开的流 | `disconnectGraceSeconds` | 10 秒（AOA 20 秒） |
| 连着时杀接收端 App | iOS 发 `closing` → Mac 立刻结束会话 | 0 秒；重开 App 后必须落在 10 秒窗口内才会自动连 |
| 锁屏 | iOS 发 `sleeping` → Mac 结束会话并等唤醒 | 无期限（这就是本次修掉的问题） |

所以官方「杀进程再打开还能自动连」依赖 10 秒窗口：Mac 端 12 秒内重启或手机在窗口内
重新广播，都算；窗口一过，官方一律要求手动点。我们这边 38.7 已经改成按 install id
识别、随时出现随时连（无窗口），所以 iOS 那三步成立；现在补上「从没连上的会话」的预算，
把官方没有的那半截也收敛掉。

276 个单测通过，新增 4 条预算断言。提交 `ffc5b87`。
