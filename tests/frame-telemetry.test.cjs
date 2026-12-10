'use strict';
// Runs against the REAL production FrameTelemetry.ets compiled by run.sh.
const assert = require('assert');
const path = require('path');

const build = process.env.OD_TS_BUILD;
if (!build) {
  console.error('OD_TS_BUILD is not set; run via tests/run.sh');
  process.exit(2);
}
const F = require(path.join(build, 'FrameTelemetry.js'));

let pass = 0;
function check(name, fn) {
  fn();
  pass++;
  console.log('  PASS ' + name);
}

function ascii(s) {
  return new Uint8Array(Buffer.from(s, 'ascii'));
}
const SC = [0, 0, 0, 1, 0x26, 0x01, 0x02];
function wire(prefix, nal) {
  const p = ascii(prefix);
  const n = Uint8Array.from(nal || SC);
  const out = new Uint8Array(p.length + n.length);
  out.set(p, 0);
  out.set(n, p.length);
  return out;
}
function firstFour(frame) {
  return Array.from(frame.video.slice(0, 4)).join(',');
}

check('telemetry prefix is parsed and video starts at the start code', () => {
  const r = F.stripFrame(wire('{"cap":1000,"snd":1005}', SC));
  assert.strictEqual(r.telemetry.capMs, 1000);
  assert.strictEqual(r.telemetry.sndMs, 1005);
  assert.strictEqual(r.prefixLength, 23);
  assert.strictEqual(firstFour(r), '0,0,0,1');
  assert.strictEqual(r.video.length, SC.length);
});

check('frame with no prefix still decodes', () => {
  const r = F.stripFrame(wire('', SC));
  assert.strictEqual(r.telemetry, null);
  assert.strictEqual(r.prefixLength, 0);
  assert.strictEqual(firstFour(r), '0,0,0,1');
});

check('no start code yields empty video', () => {
  const r = F.stripFrame(ascii('{"cap":1,"snd":2}'));
  assert.strictEqual(r.video.length, 0);
  assert.strictEqual(r.telemetry, null);
});

check('3-byte start code is not a valid frame (PROTOCOL 5.1)', () => {
  const r = F.stripFrame(Uint8Array.from([0, 0, 1, 0x26, 0x01]));
  assert.strictEqual(r.video.length, 0);
});

check('malformed JSON prefix is non-fatal', () => {
  const r = F.stripFrame(wire('{broken', SC));
  assert.strictEqual(r.telemetry, null);
  assert.strictEqual(firstFour(r), '0,0,0,1');
});

check('prefix missing snd is rejected', () => {
  const r = F.stripFrame(wire('{"cap":1000}', SC));
  assert.strictEqual(r.telemetry, null);
});

check('unknown telemetry fields are ignored', () => {
  const t = F.parseTelemetry(ascii('{"cap":10,"snd":12,"extra":"x"}'));
  assert.strictEqual(t.capMs, 10);
  assert.strictEqual(t.sndMs, 12);
});

check('NUL byte in prefix rejects telemetry', () => {
  const p = new Uint8Array([123, 0, 125]);
  assert.strictEqual(F.parseTelemetry(p), null);
});

check('non-numeric cap/snd rejected', () => {
  assert.strictEqual(F.parseTelemetry(ascii('{"cap":"1","snd":2}')), null);
});

check('computeLag splits encode / net / capAge with a positive offset', () => {
  // local = sender + 50; receiveLocal=1100 -> senderNow=1050
  const lag = F.computeLag({ capMs: 1000, sndMs: 1005 }, 1100, 50);
  assert.strictEqual(lag.encodeMs, 5);
  assert.strictEqual(lag.netMs, 45);
  assert.strictEqual(lag.capAgeMs, 50);
});

check('computeLag handles a negative clock offset', () => {
  const lag = F.computeLag({ capMs: 2000, sndMs: 2010 }, 2050, -20);
  assert.strictEqual(lag.encodeMs, 10);
  assert.strictEqual(lag.netMs, 60);
  assert.strictEqual(lag.capAgeMs, 70);
});

check('unsynchronised clock never produces negative latency', () => {
  const lag = F.computeLag({ capMs: 9000, sndMs: 9001 }, 1000, 0);
  assert.strictEqual(lag.encodeMs, 1);
  assert.strictEqual(lag.netMs, 0);
  assert.strictEqual(lag.capAgeMs, 0);
});

check('smooth takes the first sample and converges afterwards', () => {
  assert.strictEqual(F.smooth(0, 100, 0.2), 100);
  const a = F.smooth(100, 200, 0.2);
  assert.ok(a > 100 && a < 200);
  assert.strictEqual(Math.round(F.smooth(100, 100, 0.2)), 100);
});

console.log('FrameTelemetry: ' + pass + '/' + pass + ' PASS');
