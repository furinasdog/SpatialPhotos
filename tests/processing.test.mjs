import assert from 'node:assert/strict';
import { test } from 'node:test';
import { ImportPlan, Phase, estimatedFraction, label, photoProgress, totalProgress } from '../entry/src/main/ets/model/ImportPlan.ts';
import { fromDirectory, needsEnhancement, superSize } from '../entry/src/main/ets/model/Photo.ts';
import { Spring } from '../entry/src/main/ets/model/Kinetics.ts';
import { ComposerMotion, Quality } from '../entry/src/main/ets/model/ComposerMotion.ts';
import { Ripples } from '../entry/src/main/ets/model/Ripples.ts';

test('low-resolution prompt compares the short dimension strictly against physical width', () => {
  assert.equal(needsEnhancement(1084, 1602, 1084), false);
  assert.equal(needsEnhancement(2482, 1083, 1084), true);
  assert.equal(needsEnhancement(1083, 2482, 1084), true);
  assert.equal(needsEnhancement(1280, 1280, 1084), false);
  assert.deepEqual(superSize(1079, 2401, 4), {width: 1841, height: 4096});
  assert.deepEqual(superSize(1079, 1920, 2), {width: 2158, height: 3840});
  assert.deepEqual(superSize(644, 723, 4), {width: 2576, height: 2892});
  assert.throws(() => superSize(644, 723, 3), /BAD_SCALE/);
  const id = '1730000000123_234567_4000x3000_x4_q';
  const item = fromDirectory('/files', id);
  assert.ok(item.detailed);
  assert.equal(item.multiplier, 4);
  assert.equal(fromDirectory('/files', id.replace('x4_', 'x3_')), undefined);
  assert.equal(fromDirectory('/files', id.replace('4000', '4097')).width, 4097);
  assert.equal(fromDirectory('/files', id.replace('4000', '32769')), undefined);
  assert.deepEqual(superSize(1208, 680, 4, false), {width:4832,height:2720});
  assert.throws(() => superSize(10000, 8000, 4, false), /SR_CAPACITY/);
  assert.ok(needsEnhancement(4000, 3000, 1084, true));
});

test('one choice per batch, and only eligible photos receive the requested model', () => {
  for (const q of [-1, 1]) {
    const skip = new ImportPlan(7, 0);
    assert.equal(skip.choose(q), Phase.Staging);
    assert.equal(skip.factor, 1);
    const keep = new ImportPlan(5, 3);
    assert.equal(keep.choose(q), Phase.UpscaleChoice);
    assert.equal(keep.choose(-1), Phase.Staging);
    assert.equal(keep.factorFor(true), 1);
    for (const style of [-1, 1]) {
      const plan = new ImportPlan(20, 4);
      assert.equal(plan.choose(q), Phase.UpscaleChoice);
      assert.equal(plan.choose(1), Phase.Style);
      assert.ok(plan.back());
      assert.equal(plan.phase, Phase.UpscaleChoice);
      assert.ok(plan.back());
      assert.equal(plan.phase, Phase.Choose);
      assert.equal(plan.choose(q), Phase.UpscaleChoice);
      assert.equal(plan.choose(1), Phase.Style);
      assert.equal(plan.choose(style), Phase.Staging);
      assert.ok(!plan.back());
      assert.equal(plan.quality, q);
      assert.equal(plan.factorFor(true), style < 0 ? 4 : 2);
      assert.equal(plan.factorFor(false), 1);
      assert.equal(label(Phase.Style, style), style === -1 ? '二次元' : '现实');
    }
  }
});

test('opaque estimates never claim completion and mixed-batch progress is monotonic', () => {
  assert.ok(estimatedFraction(1e8, 1) < 1);
  let prev = 0;
  const factors = [1,4,2,1];
  for (const [i, factor] of factors.entries()) {
    const sequence = [Phase.Reading];
    if (factor !== 1) sequence.push(Phase.Upscale, Phase.Enhanced);
    sequence.push(...(i ? [Phase.Base, Phase.Repair] : [Phase.Depth]), Phase.Writing, Phase.Thumbnail,
      Phase.Reveal, Phase.Commit);
    for (const phase of sequence) {
      for (const u of [0, .25, .5, 1]) {
        const n = totalProgress(phase, i, factors.length, photoProgress(phase, factor, u));
        assert.ok(n >= prev && n < 100);
        prev = n;
      }
    }
  }
  assert.equal(totalProgress(Phase.Done, 3, 4, 100), 100);
});

test('retargeted spring retains position, velocity and acceleration at the boundary', () => {
  const axis = new Spring(72);
  axis.step(0, .117, .48, .6);
  const before = [axis.value, axis.speed, axis.acceleration];
  axis.step(-91, 0, .29, .71);
  for (const [i, v] of [axis.value, axis.speed, axis.acceleration].entries()) assert.ok(Math.abs(v - before[i]) < 1e-7);
  const m = new ComposerMotion();
  m.configure(360, false);
  for (const dir of [Quality.High, Quality.High, Quality.Fast]) {
    m.tap(dir);
    const decisions = Array.from({length: 20}, () => m.advance(1/120)).filter(x => x !== 0);
    assert.deepEqual(decisions, [dir]);
    const p = m.pose();
    m.reoffer();
    assert.equal(m.pose().x, p.x);
    assert.equal(m.pose().roll, p.roll);
  }
});

test('waves preserve boundary texels and do not fold the grid in portrait or panoramic crops', () => {
  const r = new Ripples();
  for (const [w,h] of [[1000,750],[720,1430],[40,1050]]) {
    const n = r.side;
    for (let t=0; t<=90; t++) {
      r.update(w, h, t/25, 1, t < 30 ? 0 : (t-30)/60);
      for (let j=0; j<=n; j++) for (let i=0; i<=n; i++) {
        const k = 2 * (j*(n+1)+i);
        const x = r.points[k], y = r.points[k+1];
        if (i === 0 || i === n || j === 0 || j === n) {
          assert.ok(Math.abs(x-i*w/n) < .00001 && Math.abs(y-j*h/n) < .00001);
        }
        if (i > 0) assert.ok(x > r.points[k-2]);
        if (j > 0) assert.ok(y > r.points[k-2*(n+1)+1]);
      }
    }
  }
});
