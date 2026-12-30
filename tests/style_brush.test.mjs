import assert from 'node:assert/strict';
import { test } from 'node:test';
import { ImportPlan, Phase, styleFeedback, styleFactor } from '../entry/src/main/ets/model/ImportPlan.ts';
import { Brush } from '../entry/src/main/ets/model/Brush.ts';

test('both classes require 85 percent confidence, invalid scores always defer', () => {
  assert.equal(styleFactor(0.85), 4);
  assert.equal(styleFactor(0.15), 2);
  assert.match(styleFeedback(0.15), /非二次元.*85%/);
  assert.match(styleFeedback(0.89), /自动识别为二次元/);
  for (const n of [-1, 1.1, 0.1501, 0.5, 0.84999, NaN, Infinity]) {
    assert.equal(styleFactor(n), 0);
    assert.match(styleFeedback(n), /手动/);
  }
});

test('recognize only eligible photos, one manual choice leaves confident items alone', () => {
  const plan = new ImportPlan(5, 4);
  plan.choose(1);
  plan.choose(1);
  plan.record(0, 0.95);
  plan.record(2, 0.08);
  plan.record(3, 0.48);
  assert.throws(() => plan.finishScan(), /INCOMPLETE/);
  plan.record(4, -1);
  assert.equal(plan.finishScan(), Phase.Style);
  assert.deepEqual(plan.undecided, [3, 4]);
  assert.equal(plan.choose(1), Phase.Staging);
  assert.deepEqual([0,1,2,3,4].map(i => plan.factorFor(i !== 1, i)), [4,1,2,2,2]);
});

test('back clears an earlier scan and an all-confident batch skips manual classification', () => {
  const plan = new ImportPlan(2, 2);
  plan.choose(-1);
  plan.choose(1);
  plan.record(0, 0.99);
  plan.record(1, 0.5);
  assert.equal(plan.finishScan(), Phase.Style);
  assert.ok(plan.back());
  plan.choose(1);
  plan.record(0, 0.02);
  plan.record(1, 0.94);
  assert.equal(plan.finishScan(), Phase.Staging);
  assert.deepEqual([plan.factorFor(true, 0), plan.factorFor(true, 1)], [2, 4]);
});

test('brush stores round taps, clips strokes, supports undo and clearing without mutating snapshots', () => {
  const brush = new Brush();
  brush.begin(0.25, 0.5, 0.125);
  brush.move(-2, 2);
  brush.end();
  brush.move(0.2, 0);
  brush.begin(1, 1, 0.0625);
  brush.end();
  assert.equal(brush.count, 2);
  const original = new Float32Array(brush.buffer());
  brush.undo();
  assert.deepEqual([...new Float32Array(brush.buffer())], [0.25,0.5,0.25,0.5,0.125,0.25,0.5,0,1,0.125]);
  assert.equal(brush.count, 1);
  brush.clear();
  brush.undo();
  assert.equal(brush.length, 0);
  assert.equal(original.length, 15);
  for (let i = 0; i < 17000; i++) brush.begin(0, 0, 0.02);
  assert.equal(brush.count, 16384);
  brush.undo();
  assert.equal(brush.full, false);
});
