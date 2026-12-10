#!/usr/bin/env node
'use strict';
/**
 * pv3 链路探针：用真身协议判断一条 loopback TCP 端点能不能承载 OpenDisplay 推流。
 *
 * 端点可以是 hdc fport（本脚本自己接线）、SSH 隧道、iproxy，或者任何把
 * 「设备 :9000」搬到 Mac 本地的通道。Mac Sender 里 `-host/-port` 那条排水口
 * 走的就是这个形态，所以探针量到的数字对 App 直接有效。
 *
 *   node tools/pv3-probe.cjs --hdc                     # 握手 + 观察 ping 稳定度
 *   node tools/pv3-probe.cjs --hdc --flood             # 再加隧道吞吐上限
 *   node tools/pv3-probe.cjs --hdc --mbps 40 --seconds 20   # 定速压测
 *   node tools/pv3-probe.cjs --local 9100              # 已经有端点，只测它
 *   node tools/pv3-probe.cjs --hdc --keep              # 保留 forward，交给真 App
 *
 * 测的是隧道，不是编解码：吞吐负载是填 0xAB 的定长帧，不含 Annex B 起始码，
 * 接收端 stripFrame 找不到起始码就把整帧丢掉，**不进解码器、不上屏**，所以
 * 压测不会污染接收端状态，也不需要 ffmpeg。
 *
 * 探针扮演 sender：收 hello → 回 welcome / streamConfig → 回 pong。
 */

const net = require('net');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { once } = require('events');
const { spawnSync } = require('child_process');

const PV = 3;
// ReceiverSession.ets: MAX_FRAME_BYTES / JSON_LIMIT。超过 JSON_LIMIT 才走
// section 4 的视频判定，所以吞吐帧必须 ≥ 32768。
const MAX_FRAME = 64 * 1024 * 1024;
const JSON_LIMIT = 32768;

function say(line = '') { process.stdout.write(line + '\n'); }
function fail(msg, code = 2) {
  process.stderr.write('✗ ' + msg + '\n');
  process.exit(code);
}
function usage() {
  say('pv3 链路探针');
  say('');
  say('  node tools/pv3-probe.cjs --hdc [--serial KEY] [--remote 9000] [--local N]');
  say('                           [--observe 5] [--flood | --mbps N] [--seconds N]');
  say('                           [--chunk BYTES] [--keep] [--json]');
  say('  node tools/pv3-probe.cjs [--host 127.0.0.1] --local N [...]');
  say('');
  say('  --hdc       自己找 hdc、列设备、建 forward，退出时回收（除 --keep）');
  say('  --keep      保留 forward 并在最后打印交给真 App 的启动命令');
  say('  --flood     不限速压到隧道上限（默认不压，只握手）');
  say('  --mbps N    按 N Mbps 定速压测，用来验证「某个码率能不能稳住」');
  say('  判读：Best 预设 18 Mbps / Balanced 10 / Fast 6（StreamConfiguration.swift）。');
  say('        隧道要留 2 倍余量，否则遇到 I 帧峰值就掉帧。');
}

function parseArgs(argv) {
  const o = {
    hdc: false, serial: null, host: '127.0.0.1', remote: 9000, local: null,
    observe: 5, seconds: 10, mbps: null, flood: false,
    chunk: 256 * 1024, keep: false, json: false,
  };
  for (let i = 2; i < argv.length; i++) {
    const a = argv[i];
    const next = () => {
      if (i + 1 >= argv.length) fail(`${a} 后面缺一个值`);
      return argv[++i];
    };
    switch (a) {
      case '--hdc': o.hdc = true; break;
      case '--serial': o.serial = next(); break;
      case '--host': o.host = next(); break;
      case '--remote': o.remote = Number(next()); break;
      case '--local': o.local = Number(next()); break;
      case '--observe': o.observe = Number(next()); break;
      case '--seconds': o.seconds = Number(next()); break;
      case '--mbps': o.mbps = Number(next()); break;
      case '--flood': o.flood = true; break;
      case '--chunk': o.chunk = Number(next()); break;
      case '--keep': o.keep = true; break;
      case '--json': o.json = true; break;
      case '-h': case '--help': usage(); process.exit(0); break;
      default: fail(`不认识的参数 ${a}`);
    }
  }
  if (o.chunk < JSON_LIMIT) fail(`--chunk 至少 ${JSON_LIMIT}（低于它会被当成 JSON 判定）`);
  if (o.chunk > MAX_FRAME) fail(`--chunk 不能超过 ${MAX_FRAME}`);
  if (o.local == null && !o.hdc) fail('要给 --local，或者用 --hdc 让脚本自己接线');
  if (o.mbps != null && o.mbps <= 0) fail('--mbps 必须为正数');
  return o;
}

// ---------------------------------------------------------------- hdc plumbing

/** 与 Mac/Hdc.swift 的 executableURL() 同序：SDK 环境变量 → DevEco 固定路径
 *  → ~/Library/Huawei/Sdk → PATH → Homebrew。GUI 不继承登录 shell 的 PATH，
 *  但这里是终端脚本，仍然按同一顺序找，避免两边行为分叉。 */
function findHdc() {
  const cands = [];
  for (const key of ['DEVECO_SDK_HOME', 'HOS_SDK_HOME', 'OHOS_SDK_HOME', 'HARMONY_SDK_HOME']) {
    const v = process.env[key];
    if (v) {
      cands.push(path.join(v, 'default/openharmony/toolchains/hdc'));
      cands.push(path.join(v, 'openharmony/toolchains/hdc'));
    }
  }
  cands.push('/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc');
  const huawei = path.join(os.homedir(), 'Library/Huawei/Sdk');
  if (fs.existsSync(huawei)) {
    for (const d of fs.readdirSync(huawei)) {
      cands.push(path.join(huawei, d, 'default/openharmony/toolchains/hdc'));
      cands.push(path.join(huawei, d, 'openharmony/toolchains/hdc'));
    }
  }
  const which = spawnSync('/usr/bin/which', ['hdc'], { encoding: 'utf8' });
  if (which.status === 0 && which.stdout.trim()) cands.push(which.stdout.trim());
  cands.push('/opt/homebrew/bin/hdc', '/usr/local/bin/hdc');
  for (const c of cands) {
    try { fs.accessSync(c, fs.constants.X_OK); return c; } catch { /* next */ }
  }
  return null;
}

function hdc(bin, args) {
  const r = spawnSync(bin, args, { encoding: 'utf8', timeout: 20000 });
  return { code: r.status, out: ((r.stdout || '') + (r.stderr || '')).trim(), error: r.error };
}

/** `hdc list targets -v` 实测：`<key>\t\tUSB\tConnected\tlocalhost\thdc`
 *  （中间两列之间是双 tab，所以按空白塌缩切）。 */
function listTargets(bin) {
  const r = hdc(bin, ['list', 'targets', '-v']);
  const rows = [];
  for (const line of r.out.split('\n')) {
    const t = line.trim();
    if (!t || /^\[(Empty|Fail)\]/.test(t)) continue;
    const f = t.split(/\s+/);
    if (f.length < 3) continue;
    rows.push({ key: f[0], kind: f[1], state: f[2], host: f[3] || '' });
  }
  return { rows, raw: r.out, code: r.code };
}

function freeLocalPort() {
  return new Promise((resolve, reject) => {
    const s = net.createServer();
    s.once('error', reject);
    s.listen(0, '127.0.0.1', () => {
      const p = s.address().port;
      s.close(() => resolve(p));
    });
  });
}

function fportList(bin, key) {
  return hdc(bin, ['-t', key, 'fport', 'ls']).out;
}

function fportAdd(bin, key, local, remote) {
  const r = hdc(bin, ['-t', key, 'fport', `tcp:${local}`, `tcp:${remote}`]);
  return { ok: r.code === 0 && !/\bFail\b/i.test(r.out), out: r.out };
}

/** 设备掉线后 `-t` 可能被拒；退化成不带 -t 的全局回收（Hdc.swift 同策略）。 */
function fportRemove(bin, key, local, remote) {
  let r = hdc(bin, ['-t', key, 'fport', 'rm', `tcp:${local}`, `tcp:${remote}`]);
  if (r.code !== 0 || /\bFail\b/i.test(r.out)) {
    r = hdc(bin, ['fport', 'rm', `tcp:${local}`, `tcp:${remote}`]);
  }
  return r.out;
}

// ---------------------------------------------------------------- pv3 on the wire

function frame(obj) {
  const p = Buffer.from(JSON.stringify(obj), 'utf8');
  const h = Buffer.alloc(4);
  h.writeUInt32BE(p.length);
  return Buffer.concat([h, p]);
}

/** PROTOCOL.md 4：len < 32768，首字节 '{'，且无 NUL。 */
function isControl(payload) {
  if (payload.length === 0 || payload.length >= JSON_LIMIT) return false;
  if (payload[0] !== 0x7b) return false;
  return payload.indexOf(0) === -1;
}

function median(xs) {
  if (!xs.length) return 0;
  const s = [...xs].sort((a, b) => a - b);
  return s[Math.floor(s.length / 2)];
}
function pct(xs, p) {
  if (!xs.length) return 0;
  const s = [...xs].sort((a, b) => a - b);
  return s[Math.min(s.length - 1, Math.floor(s.length * p))];
}

function sleep(ms) {
  return new Promise((r) => setTimeout(r, Math.max(0, ms)));
}

/**
 * 拨号并容忍 ECONNREFUSED 重试：hdc 的 fport 输出 `Forward` 之后，它自己的
 * loopback 监听还要一小会儿才起来（实测 100–300 ms）。不重试的话，探针量到的
 * 就是「握手 3 秒」而不是隧道延迟。
 */
function dial(host, port, attempts = 24, gapMs = 250) {
  return new Promise((resolve, reject) => {
    const attempt = (left) => {
      const s = net.connect({ host, port });
      s.setNoDelay(true);
      const onError = (e) => {
        s.removeAllListeners();
        s.on('error', () => { });
        s.destroy();
        if (left > 0) setTimeout(() => attempt(left - 1), gapMs);
        else reject(e);
      };
      s.once('error', onError);
      s.once('connect', () => {
        s.removeListener('error', onError);
        resolve(s);
      });
    };
    attempt(attempts);
  });
}

/**
 * 收尾必须走 FIN，不能 RST。实测（2026-12-10）：压测退出时 `destroy()` 发 RST，
 * 鸿蒙 netstack 会把该 clientId 记成失效（hilog：`not find clientId` /
 * `client fd is invalid`），下一个连接 accept 了但 hello 发不出去，接收端就
 * 永久卡在「等待电脑连接」，只能重启 App。所以先让接收端把缓冲嚼完再 end()。
 */
async function closeGracefully(socket, drainMs = 0) {
  if (socket.destroyed) return;
  if (drainMs) await sleep(drainMs);
  await new Promise((resolve) => {
    const done = () => resolve();
    socket.once('close', done);
    socket.end();
    const t = setTimeout(() => { socket.destroy(); done(); }, 3000);
    if (t.unref) t.unref();
  });
}

async function flood(socket, opts) {
  // 全是 0xAB：不含 00 00 00 01，接收端 stripFrame() 找不到起始码 → 整帧丢弃。
  const payload = Buffer.alloc(opts.chunk, 0xab);
  const header = Buffer.alloc(4);
  header.writeUInt32BE(payload.length);

  // 定速模式按「已发字节 / 目标速率」配速；不限速模式跑到时限为止。
  const rate = opts.mbps ? (opts.mbps * 1e6) / 8 : Infinity; // bytes/s
  const budget = Number.isFinite(rate) ? rate * opts.seconds : Infinity;
  const start = Date.now();
  const deadline = start + opts.seconds * 1000;
  let bytes = 0, writes = 0, drainTotal = 0, drainMax = 0, paceTotal = 0;
  const writeMs = [];

  while (Date.now() < deadline && bytes < budget) {
    const t = process.hrtime.bigint();
    socket.write(header);
    if (!socket.write(payload)) {
      const d = process.hrtime.bigint();
      await once(socket, 'drain');
      const waited = Number(process.hrtime.bigint() - d) / 1e6;
      drainTotal += waited;
      drainMax = Math.max(drainMax, waited);
    }
    writeMs.push(Number(process.hrtime.bigint() - t) / 1e6);
    bytes += payload.length;
    writes++;
    if (socket.destroyed) break;
    if (Number.isFinite(rate)) {
      // 本地 loopback 一发就是几十 Gbps，不配速的话定速测试毫无意义。
      const behind = (bytes / rate) * 1000 - (Date.now() - start);
      if (behind > 1) {
        paceTotal += behind;
        await sleep(behind);
      }
    }
  }
  return { bytes, writes, drainTotal, drainMax, writeMs, paceTotal };
}

// ---------------------------------------------------------------- main

const results = {
  device: null, endpoint: null, hello: null,
  handshakeMs: null, observeMs: null, pings: null,
  throughput: null, verdict: null,
};

async function main() {
  const opts = parseArgs(process.argv);
  let bin = null;
  let serial = null;
  let local = opts.local;
  let createdForward = false;
  const log = opts.json ? () => { } : say;

  if (opts.hdc) {
    bin = findHdc();
    if (!bin) {
      fail('找不到 hdc：装 DevEco Studio，或 export DEVECO_SDK_HOME，或把 toolchains 放进 PATH。');
    }
    log(`hdc     ${bin}`);
    const { rows, raw } = listTargets(bin);
    if (!rows.length) {
      fail(`hdc list targets -v 没有目标。原始输出：\n${raw || '(空)'}\n`
        + '排查：数据线是否只供电不通数据 / 设备是否已授权调试 / hdc 服务是否起。');
    }
    serial = opts.serial;
    if (!serial) {
      const connected = rows.filter((r) => r.state.toLowerCase() === 'connected');
      if (connected.length > 1) {
        fail(`多台设备：${connected.map((r) => r.key).join(', ')}，用 --serial 指定。`);
      }
      if (!connected.length) {
        const detail = rows.map((r) => `${r.key} ${r.state}`).join(' / ');
        fail(`没有 Connected 的目标（当前：${detail}）。\n`
          + 'Offline 的常见原因：设备锁屏/未确认「允许调试」/ 用的是充电线。'
          + '接收端 App 要先在设备上打开（它自己是监听方，先发 hello）。');
      }
      serial = connected[0].key;
    } else if (!rows.some((r) => r.key === serial)) {
      fail(`--serial ${serial} 不在列表里：${rows.map((r) => r.key).join(', ')}`);
    }
    const row = rows.find((r) => r.key === serial);
    if (row.state.toLowerCase() !== 'connected') {
      fail(`设备 ${serial} 当前 ${row.state}，需要 Connected。`);
    }
    results.device = { serial, kind: row.kind, state: row.state };

    if (local == null) local = await freeLocalPort();
    if (fportList(bin, serial).includes(`tcp:${local} tcp:${opts.remote}`)) {
      log(`forward 复用已有 tcp:${local} → ${serial}:tcp:${opts.remote}`);
    } else {
      const add = fportAdd(bin, serial, local, opts.remote);
      if (!add.ok) {
        fail(`hdc fport 失败：${add.out || '(无输出)'}\n`
          + `排查：hdc fport ls 里 tcp:${local} 是否被别的进程占了（换 --local），`
          + '或设备上 :9000 是否已经有会话占着。');
      }
      createdForward = true;
      log(`forward tcp:${local} → ${serial}:tcp:${opts.remote}`);
    }
  }

  const host = opts.hdc ? '127.0.0.1' : opts.host;
  results.endpoint = `${host}:${local}`;
  const stats = { control: 0, video: 0, badLength: 0, pings: [], helloT: null, connectMs: null };
  log(`拨号    ${host}:${local}（设备 :${opts.remote}）`);

  // hdc 的 `fport` 命令返回时，它自己的监听未必已经 ready（实测差几百毫秒）。
  // 立刻 connect 会被内核拒绝，重试到就绪为止；否则量出来的「握手 3 秒」全是
  // 这个竞态，跟隧道本身没关系。
  const startedDial = Date.now();
  let socket;
  try {
    socket = await dial(host, local);
  } catch (e) {
    cleanup();
    fail(`连不上 ${host}:${local}：${e.code || e.message}\n`
      + (opts.hdc ? `forward 建了但端口没通，检查 hdc fport ls 里 tcp:${local} 是否还在。` : ''));
  }
  stats.connectMs = Date.now() - startedDial;

  // ---- 拆帧
  let buf = Buffer.alloc(0);
  let helloResolve = null, helloReject = null;
  const helloSeen = new Promise((res, rej) => { helloResolve = res; helloReject = rej; });

  socket.on('data', (chunk) => {
    buf = buf.length ? Buffer.concat([buf, chunk]) : chunk;
    let off = 0;
    while (buf.length - off >= 4) {
      const len = buf.readUInt32BE(off);
      if (len === 0 || len >= MAX_FRAME) {
        stats.badLength++;
        buf = Buffer.alloc(0);
        return;
      }
      if (buf.length - off - 4 < len) break;
      const payload = buf.subarray(off + 4, off + 4 + len);
      off += 4 + len;
      if (isControl(payload)) {
        stats.control++;
        let msg = null;
        try { msg = JSON.parse(payload.toString('utf8')); } catch { /* 非致命 */ }
        if (msg) {
          if (msg.type === 'hello') {
            stats.helloT = Date.now();
            helloResolve(msg);
          } else if (msg.type === 'ping') {
            stats.pings.push(Date.now());
            socket.write(frame({ type: 'pong', t: msg.t, mt: Date.now() }));
          }
        }
      } else {
        stats.video++;
      }
    }
    buf = off >= buf.length ? Buffer.alloc(0) : buf.subarray(off);
  });

  socket.on('error', (e) => {
    helloReject(new Error(`连接 ${host}:${local} 失败：${e.code || e.message}`));
  });
  socket.on('close', () => {
    if (!stats.helloT) helloReject(new Error('连接被关闭，没收到 hello'));
  });

  const timer = setTimeout(() => {
    helloReject(new Error(`${host}:${local} 通了但 8 秒内没有 hello。\n`
      + '这不是隧道问题，是设备上没有接收端在监听：先把 OpenDisplay 打开（接收端是监听方，'
      + '连上后由它先发 hello）。'));
  }, 8000);

  let hello;
  try {
    hello = await helloSeen;
  } catch (e) {
    clearTimeout(timer);
    await closeGracefully(socket, 0);
    cleanup();
    fail(e.message);
  }
  clearTimeout(timer);
  results.hello = hello;
  results.handshakeMs = Date.now() - startedDial;

  const caps = Array.isArray(hello.videoCaps) && hello.videoCaps.length ? hello.videoCaps[0] : {};
  log(`握手    ${results.handshakeMs} ms 内收到 hello`
    + `（TCP 建立 ${stats.connectMs ?? '?'} ms，hello 再 ${results.handshakeMs - (stats.connectMs ?? 0)} ms）`);
  log(`        id=${hello.id ?? '?'} pv=${hello.pv ?? '?'} device=${hello.device ?? '?'}`);
  log(`        panel=${hello.pixelsWide ?? '?'}x${hello.pixelsHigh ?? '?'} @${hello.scale ?? '?'}`
    + ` cursorPort=${hello.cursorPort ?? 0} caps=${caps.codec ?? '?'}`
    + ` ${caps.maxWidth ?? '?'}x${caps.maxHeight ?? '?'}@${caps.maxFrameRate ?? '?'}`);
  if (hello.pv !== PV) log(`        ⚠️ hello.pv=${hello.pv}，探针按 pv3 通信，继续但结果仅作参考`);

  socket.write(frame({ type: 'welcome', pv: PV, min: 1 }));
  socket.write(frame({
    type: 'streamConfig',
    codec: caps.codec || 'hevc',
    width: caps.maxWidth || hello.pixelsWide || 0,
    height: caps.maxHeight || hello.pixelsHigh || 0,
    framesPerSecond: caps.maxFrameRate || 60,
  }));
  log('        welcome + streamConfig 已发');

  // ---- 观察期：ping 是接收端每 2s 一条，间隔被拉长说明控制面在饿
  if (opts.observe > 0) {
    log(`观察    ${opts.observe}s（看 ping 节奏，判断空闲时隧道稳不稳）`);
    await new Promise((r) => setTimeout(r, opts.observe * 1000));
    const during = stats.pings.filter((t) => t > startedDial + 200);
    const gaps = during.slice(1).map((t, i) => t - during[i]);
    results.observeMs = opts.observe * 1000;
    results.pings = {
      count: during.length,
      medianGap: Math.round(median(gaps)),
      maxGap: gaps.length ? Math.max(...gaps) : null,
    };
    if (opts.observe >= 4) {
      log(`        ping ${during.length} 条，间隔中位 ${median(gaps)} ms，最长 ${gaps.length ? Math.max(...gaps) : '-'} ms`);
      if (during.length === 0) log('        ⚠️ 一条 ping 都没收到：接收端 liveness 可能已经判定你掉线');
    }
  }

  // ---- 吞吐
  if (opts.flood || opts.mbps != null) {
    const pingsBefore = stats.pings.length;
    log(`压测    ${opts.mbps ? opts.mbps + ' Mbps 定速' : '不限速'}，` +
      `${opts.seconds}s，帧长 ${(opts.chunk / 1024).toFixed(0)} KiB（0xAB 填充，接收端丢弃不进解码器）`);
    const t0 = Date.now();
    const r = await flood(socket, opts);
    const secs = (Date.now() - t0) / 1000;
    const mbps = (r.bytes * 8) / secs / 1e6;
    const duringFlood = stats.pings.length - pingsBefore;
    const gaps = stats.pings.slice(pingsBefore + 1).map((t, i) => t - stats.pings.slice(pingsBefore)[i]);
    results.throughput = {
      bytes: r.bytes,
      seconds: Math.round(secs * 100) / 100,
      mbps: Math.round(mbps * 10) / 10,
      chunk: opts.chunk,
      writes: r.writes,
      writeP50: Math.round(pct(r.writeMs, 0.5) * 100) / 100,
      writeP95: Math.round(pct(r.writeMs, 0.95) * 100) / 100,
      writeMax: Math.round(Math.max(...r.writeMs, 0) * 100) / 100,
      drainPct: Math.round((r.drainTotal / (secs * 1000)) * 1000) / 10,
      drainMax: Math.round(r.drainMax * 10) / 10,
      pacePct: Math.round((r.paceTotal / (secs * 1000)) * 1000) / 10,
      pings: duringFlood,
      maxPingGap: gaps.length ? Math.max(...gaps) : null,
    };
    log(`        吞吐 ${(r.bytes / 1e6).toFixed(1)} MB / ${secs.toFixed(2)} s = ${mbps.toFixed(1)} Mbps`);
    log(`        单次 write p50 ${results.throughput.writeP50} / p95 ${results.throughput.writeP95}`
      + ` / max ${results.throughput.writeMax} ms`);
    log(`        背压 drain 占 ${results.throughput.drainPct}%，单次最长 ${results.throughput.drainMax} ms`);
    if (Number.isFinite(opts.mbps)) {
      log(`        配速等待占 ${results.throughput.pacePct}%（越高说明这条通道越轻松地吃下 ${opts.mbps} Mbps）`);
    }
    log(`        洪水期 ping ${duringFlood} 条，最大间隔 ${gaps.length ? Math.max(...gaps) : '-'} ms`);

    const best = 18, balanced = 10;
    let verdict;
    if (mbps >= best * 2) verdict = `✅ ${mbps.toFixed(1)} Mbps ≥ 2× Best(18)，隧道有余量，HEVC 60fps 有戏`;
    else if (mbps >= best) verdict = `⚠️ ${mbps.toFixed(1)} Mbps 只够 Best(18) 不带余量，I 帧峰值会掉帧；降到 Balanced(10) 才稳`;
    else if (mbps >= balanced) verdict = `⚠️ ${mbps.toFixed(1)} Mbps 只够 Balanced(10)，Best 免谈`;
    else verdict = `❌ ${mbps.toFixed(1)} Mbps 低于 Balanced(10)，这条通道撑不住推流`;
    results.verdict = verdict;
    log(`        结论 ${verdict}`);
    if (results.throughput.drainPct > 20) log('        ⚠️ 背压占比偏高：隧道在限速，sender 会攒帧，端到端延迟会抖');
    // 接收端 ping 是固定 2s 节奏（ReceiverSession.sendPing），所以判据要按基线
    // 的倍数算，不能按绝对值 —— 2.0s 的间隔本来就是正常值。
    const baseline = (results.pings && results.pings.medianGap) || 2000;
    const gapLimit = Math.max(3500, Math.round(baseline * 1.8));
    if (gaps.length >= 2 && Math.max(...gaps) > gapLimit) {
      log(`        ⚠️ 控制面被挤住（ping 间隔 ${Math.max(...gaps)} ms，基线 ${baseline} ms），输入回传会一起卡`);
    }
  }

  // 压测后给接收端一点时间把缓冲里的帧嚼完，再 FIN —— 见 closeGracefully 注释。
  const drained = opts.flood || opts.mbps != null;
  await closeGracefully(socket, drained ? 1500 : 0);
  cleanup();

  if (opts.keep && createdForward) {
    say('');
    say('forward 已保留，可以交给真正的 App：');
    say(`  open -a OpenDisplay --args -host ${host} -port ${local}`);
  }

  if (opts.json) {
    say(JSON.stringify(results, null, 2));
  }

  function cleanup() {
    if (!bin || !createdForward || opts.keep) return;
    const out = fportRemove(bin, serial, local, opts.remote);
    if (!opts.json && out && !/^\[Empty\]$/.test(out)) say(`清理    ${out.split('\n')[0]}`);
  }

  if (opts.keep || results.verdict) process.exit(0);
  if (!opts.flood && opts.mbps == null) {
    say('');
    say('只测了握手和 ping。加上 --flood（或 --mbps 40）才测吞吐。');
  }
}

process.on('SIGINT', () => {
  process.stderr.write('\n中断\n');
  process.exit(130);
});

main().catch((e) => fail(e && e.message ? e.message : String(e)));
