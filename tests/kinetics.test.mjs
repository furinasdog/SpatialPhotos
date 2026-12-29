import { test } from 'node:test';
import assert from 'node:assert/strict';
import { CameraFrames, CameraSpring } from '../entry/src/main/ets/model/Motion.ts';
import { Spring } from '../entry/src/main/ets/model/Kinetics.ts';
import { ComposerMotion, controlsChanged, surfaceChanged, Quality } from '../entry/src/main/ets/model/ComposerMotion.ts';

test('a fling preserves position, velocity and acceleration at the moment of release', () => {
  const s = new Spring(-20);
  s.step(70, .092, .42, .61);
  const before = [s.value, s.speed, s.acceleration];
  s.carry(-310);
  assert.deepEqual([s.value, s.speed, s.acceleration], before);
  s.step(-45, 1e-10, .25, .8);
  for (const [i, value] of [s.value, s.speed, s.acceleration].entries()) {
    assert.ok(Math.abs(value - before[i]) / Math.max(1, Math.abs(before[i])) < 1e-5);
  }
  s.snap(0);
  assert.equal(s.moving(0), false);
  s.step(0, .035, .42, .61);
  assert.equal(s.value, 0);
});

test('the same camera flick follows the same timed path at 30, 60, 90 and 120 Hz', () => {
  const paths = [];
  for (const rate of [30,60,90,120]) {
    const s = new CameraSpring();
    s.target(.32, -.41);
    for (let i = 0; i < rate / 10; i++) s.step(1 / rate, true);
    const grab = [s.x, s.y, s.vx, s.vy];
    s.release(5, -3);
    s.target(0, 0);
    assert.deepEqual([s.x, s.y, s.vx, s.vy], grab);
    const path = [];
    for (let i = 1; i <= rate; ++i) {
      s.step(1 / rate, false);
      if (i % (rate / 10) === 0) path.push(s.x, s.y);
    }
    assert.equal(s.moving(), false);
    paths.push(path);
  }
  for (const path of paths) {
    for (const [i, value] of path.entries()) assert.ok(Math.abs(value - paths[0][i]) < .00045);
  }
});

test('stationary release creates a visible, bounded coast and still rejects invalid inputs', () => {
  const s = new CameraSpring();
  s.release(5, -5);
  assert.equal(s.moving(), true);
  s.step(.04, false);
  assert.ok(s.x > .02 && s.x < .17);
  assert.ok(Math.abs(s.x + s.y) < 1e-7);
  s.target(Infinity, NaN);
  s.step(NaN, true);
  assert.ok(Number.isFinite(s.x) && Number.isFinite(s.y));
});

test('hover and sustained processing keep animating without rebuilding the controls', () => {
  const m = new ComposerMotion();
  m.configure(360, false);
  let shown = m.pose();
  function run(frames) {
    let changes = 0;
    for (let frame = 0; frame < frames; frame++) {
      m.advance(1/60);
      const next = m.pose();
      if (controlsChanged(shown, next)) {
        shown = next;
        changes++;
      }
    }
    return changes;
  }
  run(120);
  const hover = m.pose();
  assert.equal(run(600), 0);
  assert.notEqual(m.pose().y, hover.y);
  m.begin(160,240,0,.6);
  m.move(300,233,.3);
  assert.ok(run(1) > 0);
  assert.equal(shown.ready, Quality.High);
  m.release(.31);
  run(180);
  assert.equal(shown.progress, 1);
  const working = m.pose();
  assert.equal(run(600), 0);
  assert.notEqual(m.pose().pitch, working.pitch);
  m.finish();
  run(60);
  assert.ok(m.pose().end > .99);
});

function decisions(m, frames = 45) {
  return Array.from({length: frames}, () => m.advance(1 / 60)).filter(q => q !== Quality.None);
}

test('coincident timestamps still preserve the final displacement and commit exactly once', () => {
  for (const side of [Quality.Fast, Quality.High]) {
    const m = new ComposerMotion();
    m.configure(360, false);
    assert.equal(m.begin(0, 0, 1, 0), true);
    assert.equal(m.move(120 * side, 0, 1), true);
    assert.equal(m.pose().ready, side);
    m.release(1);
    m.release(1);
    assert.deepEqual(decisions(m), [side]);
  }
});

test('coalesced touches refine velocity without arming an accidental selection', () => {
  const m = new ComposerMotion();
  m.configure(360, false);
  m.begin(100, 0, 0, 0);
  const initial = m.pose();
  m.sample(226, 2, .064);
  m.sample(240, 2, .042);
  m.sample(174, 3, .088);
  assert.deepEqual(m.pose(), initial);
  assert.equal(m.move(139, 4, .102), false);
  m.release(.103);
  assert.deepEqual(decisions(m), []);
  assert.equal(m.pose().chosen, Quality.None);
});

test('corrupt or stale input never poisons a future spring or commits a choice', () => {
  const m = new ComposerMotion();
  m.configure(380, false);
  assert.equal(m.begin(0, 0, NaN, 0), false);
  assert.equal(m.begin(0, 0, 1, .5), true);
  m.sample(NaN, 3, 1.1);
  m.sample(150, Infinity, 1.15);
  assert.equal(m.move(100, NaN, 1.2), false);
  assert.equal(m.move(-142, 0, 1.25), true);
  m.release(NaN);
  assert.deepEqual(decisions(m), []);
  assert.ok(Object.values(m.pose()).every(Number.isFinite));
  assert.equal(m.begin(0, 0, 2, 0), true);
  m.move(112, 0, 2.25);
  m.release(2.25);
  assert.deepEqual(decisions(m), [Quality.High]);
});

test('hover moves at full rate while the unwarped photo is reused between visible highlight steps', () => {
  const m = new ComposerMotion();
  m.configure(370, false);
  decisions(m, 110);
  let rendered = m.pose();
  let paints = 0;
  let moves = 0;
  for (let i = 0; i < 1200; i++) {
    const before = m.pose();
    m.advance(1 / 120);
    const next = m.pose();
    if (before.y !== next.y) moves++;
    if (surfaceChanged(rendered, next)) {
      rendered = next;
      paints++;
    }
    assert.ok(Math.abs(next.light - rendered.light) < 1 / 150);
  }
  assert.equal(moves, 1200);
  assert.ok(paints > 80 && paints < moves / 3, paints + ' paints');
  const p = m.pose();
  p.emphasis = .5;
  assert.equal(surfaceChanged(rendered, p), true);
});

test('one complete pose reaches each live surface and a remount receives the current pose immediately', () => {
  const feed = new CameraFrames();
  const a = [];
  const b = [];
  const first = (x, y) => a.push([x, y]);
  const second = (x, y) => b.push([x, y]);
  feed.attach(first);
  feed.attach(first);
  feed.move(.4, .2);
  feed.move(.4, .2);
  feed.move(NaN, 5);
  feed.attach(second);
  feed.move(-.7, -.25);
  feed.detach(first);
  feed.move(0, 0);
  feed.detach(second);
  feed.move(.25, -.4);
  assert.deepEqual([feed.x, feed.y], [.25, -.4]);
  assert.deepEqual(a, [[0, 0], [.4, .2], [-.7, -.25]]);
  assert.deepEqual(b, [[.4, .2], [-.7, -.25], [0, 0]]);
});
