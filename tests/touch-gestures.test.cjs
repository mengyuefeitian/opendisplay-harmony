/**
 * Equivalence + regression tests for harmony/.../protocol/TouchGestures.ets.
 *
 * The first five cases are direct ports of upstream
 *   Android/app/src/test/java/app/opendisplay/android/protocol/TouchGesturesTest.kt
 * so our state machine can be diffed against the reference. The remaining
 * cases protect the invariant this project was missing: every `began` must be
 * matched by an `ended` or `cancelled`, on EVERY exit path.
 *
 * Run: tests/run.sh   (no device, no DevEco, no network needed)
 */
'use strict';

const assert = require('node:assert/strict');
const path = require('node:path');

const buildDir = process.env.OD_TS_BUILD;
assert.ok(buildDir, 'OD_TS_BUILD must point at the compiled TouchGestures.js');
const { TouchGestures } = require(path.join(buildDir, 'TouchGestures.js'));

let passed = 0;
function test(name, fn) {
  try {
    fn();
    passed++;
    console.log(`  PASS  ${name}`);
  } catch (e) {
    console.error(`  FAIL  ${name}`);
    console.error(e && e.stack ? e.stack : e);
    process.exitCode = 1;
  }
}

// Upstream TouchGesturesTest.kt formats with Java "%.2f" (round half up).
// JS toFixed(2) on 0.105 yields "0.10" because of binary float representation,
// so mirror the reference formatter instead of using toFixed directly.
function fmt(v, digits) {
  const k = Math.pow(10, digits);
  return (Math.round(v * k) / k).toFixed(digits);
}

function harness(slop) {
  const events = [];
  let pending = null;
  const output = {
    touch(phase, x, y) { events.push(`${phase} ${fmt(x, 2)},${fmt(y, 2)}`); },
    scroll(dx, dy) { events.push(`scroll ${fmt(dx, 1)},${fmt(dy, 1)}`); }
  };
  const scheduler = {
    schedule(_delayMs, action) { pending = action; return 1; },
    cancel(_handle) { pending = null; }
  };
  const g = new TouchGestures(output, scheduler, slop === undefined ? 10 : slop, 120);
  return {
    g,
    events,
    fireHold() { const a = pending; pending = null; if (a) a(); },
    hasHold() { return pending !== null; }
  };
}

function p(px, py) {
  return { px: px, py: py, nx: px / 1000, ny: py / 1000 };
}

function centroidOf(points) {
  let px = 0;
  let py = 0;
  for (const q of points) { px += q.px; py += q.py; }
  px /= points.length;
  py /= points.length;
  return { px: px, py: py, nx: px / 1000, ny: py / 1000 };
}

/** The invariant Mac/InputInjector.swift depends on. */
function assertPaired(events, label) {
  const began = events.filter((e) => e.startsWith('began ')).length;
  const released = events.filter((e) =>
    e.startsWith('ended ') || e.startsWith('cancelled ')).length;
  assert.equal(began, released,
    `${label}: ${began} began but ${released} ended/cancelled -> ` +
    `InputInjector.isDown would stay true. events=[${events.join(' | ')}]`);
}

// ---------------------------------------------------------------------------
// Upstream equivalence (TouchGesturesTest.kt, verbatim expectations)
// ---------------------------------------------------------------------------

test('upstream: quick tap is a whole click on lift', () => {
  const h = harness();
  h.g.down(p(100, 100));
  assert.deepEqual(h.events, []);
  h.g.up(p(101, 101));
  assert.deepEqual(h.events, ['began 0.10,0.10', 'ended 0.10,0.10']);
});

test('upstream: hold commits the press', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.fireHold();
  assert.deepEqual(h.events, ['began 0.10,0.10']);
  h.g.up(p(100, 100));
  assert.equal(h.events[h.events.length - 1], 'ended 0.10,0.10');
});

test('upstream: drag past slop starts at the landing point', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.g.move(1, p(105, 100), p(105, 100), 1);
  assert.deepEqual(h.events, ['moved 0.11,0.10']);
  h.g.move(1, p(200, 100), p(200, 100), 1);
  assert.deepEqual(h.events,
    ['moved 0.11,0.10', 'began 0.10,0.10', 'moved 0.20,0.10']);
});

test('upstream: two-finger scroll never clicks', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.g.pointerDown(2, p(150, 100));
  h.g.move(2, p(100, 120), p(150, 120), 2);
  h.g.move(2, p(100, 110), p(150, 110), 2);
  h.g.pointerUp();
  h.g.move(1, p(100, 200), p(100, 200), 2); // leftover finger: ignored
  h.g.up(p(100, 200));
  assert.deepEqual(h.events,
    ['moved 0.15,0.10', 'scroll 0.0,10.0', 'scroll 0.0,-5.0']);
});

test('upstream: second finger after commit cancels the press', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.fireHold();
  h.g.pointerDown(2, p(150, 100));
  assert.deepEqual(h.events,
    ['began 0.10,0.10', 'cancelled 0.10,0.10', 'moved 0.15,0.10']);
});

// ---------------------------------------------------------------------------
// Our regression cases: the paths that used to wedge the Mac process
// ---------------------------------------------------------------------------

test('P1: cancel() after a committed press retracts it', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.fireHold();                       // began posted, isDown=true on the Mac
  h.g.cancel();                       // page hidden / session stopped
  assert.deepEqual(h.events, ['began 0.10,0.10', 'cancelled 0.10,0.10']);
  assertPaired(h.events, 'cancel-after-commit');
});

test('P1: cancel() with nothing posted is silent', () => {
  const h = harness();
  h.g.down(p(100, 100));              // still pending, no began
  h.g.cancel();
  assert.deepEqual(h.events, []);
  assert.equal(h.hasHold(), false, 'hold timer must be cancelled');
  assert.equal(h.g.hasPendingPress(), false);
});

test('P1: cancel() during a drag retracts the press', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.g.move(1, p(200, 100), p(200, 100), 1);  // began + moved
  h.g.cancel();                              // finger slid off / app left
  assert.deepEqual(h.events,
    ['began 0.10,0.10', 'moved 0.20,0.10', 'cancelled 0.20,0.10']);
  assertPaired(h.events, 'cancel-during-drag');
});

test('P2 hardening: a new down while pressed retracts the old press', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.fireHold();
  h.g.down(p(300, 300));              // Up was lost entirely
  assert.deepEqual(h.events, ['began 0.10,0.10', 'cancelled 0.10,0.10']);
  h.fireHold();
  h.g.up(p(300, 300));
  assertPaired(h.events, 'down-while-pressed');
  assert.equal(h.g.hasPendingPress(), false);
});

test('P2: up() after a two-finger gesture emits no stray ended', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.g.pointerDown(2, centroidOf([p(100, 100), p(200, 100)]));
  h.g.up(p(100, 100));
  assert.equal(h.events.filter((e) => e.startsWith('ended ')).length, 0);
  assert.equal(h.events.filter((e) => e.startsWith('began ')).length, 0);
});

test('P2: hold timer never fires twice (commit cancels it)', () => {
  const h = harness();
  h.g.down(p(100, 100));
  h.fireHold();
  assert.equal(h.hasHold(), false);
  h.g.up(p(100, 100));
  assert.equal(h.events.filter((e) => e.startsWith('began ')).length, 1);
  assertPaired(h.events, 'single-began');
});

// ---------------------------------------------------------------------------
// Exhaustive-ish pairing invariant over every exit path
// ---------------------------------------------------------------------------

test('P1/P2 INVARIANT: every began is matched on all exit paths', () => {
  const scenarios = [
    { name: 'quick tap', run: (h) => { h.g.down(p(10, 10)); h.g.up(p(12, 12)); } },
    { name: 'hold then up', run: (h) => { h.g.down(p(10, 10)); h.fireHold(); h.g.up(p(10, 10)); } },
    { name: 'hold then cancel', run: (h) => { h.g.down(p(10, 10)); h.fireHold(); } },
    { name: 'drag then up', run: (h) => { h.g.down(p(10, 10)); h.g.move(1, p(90, 90), p(90, 90), 1); h.g.up(p(90, 90)); } },
    { name: 'drag then cancel', run: (h) => { h.g.down(p(10, 10)); h.g.move(1, p(90, 90), p(90, 90), 1); } },
    { name: 'slop move then cancel', run: (h) => { h.g.down(p(10, 10)); h.g.move(1, p(13, 13), p(13, 13), 1); } },
    { name: 'hold then second finger', run: (h) => { h.g.down(p(10, 10)); h.fireHold(); h.g.pointerDown(2, p(60, 60)); } },
    { name: 'second finger then scroll', run: (h) => { h.g.down(p(10, 10)); h.g.pointerDown(2, p(60, 60)); h.g.move(2, p(10, 30), p(60, 30), 2); } },
    { name: 'lost up then new down', run: (h) => { h.g.down(p(10, 10)); h.fireHold(); h.g.down(p(70, 70)); h.fireHold(); h.g.up(p(70, 70)); } },
    { name: 'double cancel', run: (h) => { h.g.down(p(10, 10)); h.fireHold(); h.g.cancel(); h.g.cancel(); } }
  ];
  for (const s of scenarios) {
    const h = harness();
    s.run(h);
    h.g.cancel();                     // the view's final teardown, always
    assertPaired(h.events, s.name);
    assert.equal(h.g.hasPendingPress(), false, `${s.name}: press state not cleared`);
  }
});

console.log(`\n${passed} passed${process.exitCode ? ' (with failures)' : ''}`);
