import { test } from 'node:test';
import assert from 'node:assert/strict';
import { ComposerMotion, Quality, Interaction } from '../entry/src/main/ets/model/ComposerMotion.ts';

function run(motion, seconds, hz = 120) {
  const events = [];
  for (let i = 0; i < Math.round(seconds * hz); ++i) {
    const result = motion.advance(1 / hz);
    if (result !== Quality.None) events.push(result);
  }
  return events;
}

function make(width = 360, reduced = false) {
  const m = new ComposerMotion();
  m.configure(width, reduced);
  run(m, 1.2);
  return m;
}

test('starts lifted into view, overshoots and settles independently of refresh rate', () => {
  const peak = [];
  for (const hz of [60, 90, 120]) {
    const m = new ComposerMotion();
    m.configure(360, false);
    assert.equal(m.pose().opacity, 0);
    let top = 0;
    for (let i = 0; i < hz; ++i) {
      m.advance(1 / hz);
      top = Math.max(top, m.pose().scale);
    }
    peak.push(top);
    assert.ok(top > 1.02 && top < 1.065);
    assert.ok(Math.abs(m.pose().scale - 1) < .001);
    assert.equal(m.state, Interaction.Hover);
    const y = m.pose().y;
    run(m, 1.8, hz);
    assert.ok(Math.abs(m.pose().y - y) > 6);
  }
  assert.ok(Math.max(...peak) - Math.min(...peak) < .002);
});

test('left chooses fast, right chooses high exactly once and never while held', () => {
  for (const hz of [30, 60, 90, 120]) {
    for (const sign of [-1, 1]) {
      const m = make();
      m.begin(160, 320, 0, -0.1);
      for (let n = 1; n <= hz; ++n) {
        m.move(160 + 125 * sign * n / hz, 320 + 8 * n / hz, n / hz);
        assert.equal(m.advance(1 / hz), Quality.None);
      }
      assert.equal(m.pose().ready, sign);
      assert.ok(Math.abs(m.pose().x) < 125);
      m.release(1.05);
      assert.deepEqual(run(m, .10, hz), []);
      assert.deepEqual(run(m, 1.5, hz), [sign < 0 ? Quality.Fast : Quality.High]);
      assert.equal(m.begin(0, 0, 2, 0), false);
      m.tap(Quality.Fast);
      m.tap(Quality.High);
      assert.deepEqual(run(m, .6, hz), []);
      assert.equal(m.state, Interaction.Working);
      assert.ok(Math.abs(m.pose().x) < .001);
      m.finish();
      run(m, .8, hz);
      assert.ok(m.pose().end > .99);
    }
  }
});

test('direct drag does not lag, spring can be caught during return without a pose jump', () => {
  const m = make();
  m.begin(150, 200, 0, 0.6);
  m.move(211, 207, .34);
  assert.equal(m.pose().x, 61);
  m.release(.5);
  run(m, .092);
  const p = m.pose();
  assert.ok(p.x > 0 && p.x < 61);
  assert.ok(m.begin(200, 260, .60, -.5));
  const caught = m.pose();
  for (const k of ['x', 'y', 'pitch', 'yaw', 'roll', 'scale', 'light', 'lift']) assert.equal(caught[k], p[k]);
  m.move(199, 260, .61);
  assert.ok(Math.abs(m.pose().x - p.x + 1) < .001);
  m.move(36, 260, .76);
  m.release(.77);
  assert.deepEqual(run(m, 1.2), [Quality.Fast]);
});

test('re-grab can undo a committed-looking throw, then reverse, cancel or do nothing', () => {
  for (const next of ['cancel', 'reverse', 'tap']) {
    const m = make();
    m.begin(0, 0, 0, 0);
    m.move(94, 2, .15);
    m.release(.151);
    assert.deepEqual(run(m, .116), []);
    const before = m.pose();
    assert.ok(m.begin(270, 350, .275, 0));
    m.move(270, 350, .28);
    assert.ok(Math.abs(m.pose().x - before.x) < .01);
    if (next === 'cancel') m.cancel();
    if (next === 'reverse') m.move(2, 347, .51);
    m.release(.52);
    assert.deepEqual(run(m, 1.5), next === 'reverse' ? [Quality.Fast] : []);
  }
});

test('vertical movement, tiny flicks, pull-backs, and OS cancellation never select', () => {
  for (const [x, y, t] of [[6, 1, .001], [82, 0, .55], [109, -200, .082], [66, 100, .05]]) {
    const m = make();
    m.begin(0, 0, 0, 0);
    m.move(x, y, t);
    m.release(t);
    assert.deepEqual(run(m, 1), []);
  }
  const m = make();
  m.begin(0, 0, 0, 0);
  assert.equal(m.move(94, 0, .21), true);
  assert.equal(m.move(82, 0, .22), false);
  assert.equal(m.move(93, 0, .24), false);
  m.move(60, 0, .26);
  m.release(.27);
  assert.deepEqual(run(m, 1), []);
  m.tap(Quality.High);
  m.cancel();
  assert.deepEqual(run(m, 1), []);
  assert.equal(m.chosen, Quality.None);
});

test('short purposeful flicks and both accessible tap paths select the requested quality', () => {
  for (const sign of [-1, 1]) {
    const m = make();
    m.begin(0, 0, 0, 0);
    m.move(sign * 46, 0, .05);
    m.release(.052);
    assert.deepEqual(run(m, .75), [sign]);
    for (const reduced of [false, true]) {
      const t = make(360, reduced);
      t.tap(sign);
      assert.deepEqual(run(t, 2), [sign]);
      if (reduced) assert.equal(t.pose().x, 0);
    }
  }
});

test('reduced motion removes overshoot, bobbing and tilt while preserving direct control', () => {
  const m = make(370, true);
  const idle = m.pose();
  run(m, 2);
  assert.deepEqual(m.pose(), idle);
  m.begin(120, 120, 0, .8);
  m.move(160, 220, .2);
  m.advance(.1);
  assert.equal(m.pose().x, 40);
  for (const k of ['pitch', 'yaw', 'roll']) assert.equal(m.pose()[k], 0);
  m.cancel();
  assert.equal(m.pose().x, 0);
  for (const dt of [Infinity, NaN, -10, 12]) m.advance(dt);
  assert.ok(Object.values(m.pose()).every(Number.isFinite));
});
