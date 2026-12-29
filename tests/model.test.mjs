import assert from 'node:assert/strict';
import { test } from 'node:test';
import { existsSync, statSync, readFileSync } from 'node:fs';
import { CameraSpring, Quaternion, Tilt } from '../entry/src/main/ets/model/Motion.ts';
import {
  DEPTH_BYTES, MAX_AREA, MAX_EDGE, samples, fromDirectory, scaledSize, exifCode, mirrored, rotationDegrees
} from '../entry/src/main/ets/model/Photo.ts';

const resources = new URL('../entry/src/main/resources/', import.meta.url);
const identity = new Quaternion(0, 0, 0, 1);
const time = 1_000_000_000;

test('source is constrained by both pixel count and the longest edge, without upscaling', () => {
  for (const [w, h] of [[8192, 4096], [3094, 4045], [2075, 2075], [320, 240], [80, 2400]]) {
    const s = scaledSize(w, h, MAX_EDGE);
    assert.ok(s.width * s.height <= MAX_AREA && Math.max(s.width, s.height) <= MAX_EDGE);
    assert.ok(s.width <= w && s.height <= h);
    assert.ok(Math.abs(s.width / w - s.height / h) <= 1 / Math.min(w, h));
  }
  for (const [w, h] of [[1, 2], [5, 2048], [-1, 242], [50000, 50000], [NaN, 256], [45, Infinity], [17.25, 16]]) {
    assert.throws(() => scaledSize(w, h, MAX_EDGE), /IMAGE_BOUNDS/);
  }
});

test('AVC/NV12 preparation always produces even dimensions', () => {
  for (const [w, h] of [[1921, 1081], [777, 333], [1234, 2561], [3011, 3300]]) {
    const s = scaledSize(w, h, 1280, 1280 * 960, true);
    assert.equal((s.width | s.height) & 1, 0);
    assert.ok(Math.max(s.width, s.height) <= 1280 && s.width * s.height <= 1280 * 960);
  }
});

test('all 8 EXIF tags use mirror before clockwise rotation', () => {
  const names = ['Top-left', 'top right', 'Bottom-right', 'Bottom_left', 'Left-top', 'RIGHT-TOP',
    'right-bottom', 'left-bottom'];
  const angles = [0, 0, 180, 180, 270, 90, 90, 270];
  names.forEach((tag, i) => {
    assert.equal(exifCode(tag), i + 1);
    assert.equal(exifCode(String(i + 1)), i + 1);
    assert.equal(rotationDegrees(i + 1), angles[i]);
    assert.equal(mirrored(i + 1), [2, 4, 5, 7].includes(i + 1));
  });
  assert.equal(exifCode('unknown'), 1);
});

test('only published library folders can be resolved', () => {
  const id = '1730000000123_234567_2400x1200';
  const photo = fromDirectory('/sandbox', id);
  assert.equal(photo.folder, '/sandbox/' + id);
  assert.equal(photo.sample, false);
  assert.equal(photo.created, 1730000000123);
  for (const name of ['../' + id, id + '/..', id + '/photo.jpg', '.pending_' + id,
    id.replace('2400', '2600'), id.replace('1200', '2200'), id.replace('2400', '0'), id + '\u0000']) {
    assert.equal(fromDirectory('/sandbox', name), undefined);
  }
});

test('all demos are bundled with full image, thumbnail and the complete depth map', () => {
  const list = samples();
  assert.ok(list.length > 0);
  assert.equal(new Set(list.map(p => p.id)).size, list.length);
  for (const p of list) {
    assert.ok(p.sample);
    for (const suffix of ['.jpg', '-thumb.jpg', '.depth']) {
      const file = new URL('rawfile/examples/' + p.id + suffix, resources);
      assert.ok(existsSync(file));
      if (suffix === '.depth') assert.equal(statSync(file).size, DEPTH_BYTES);
      else assert.deepEqual([...readFileSync(file).subarray(0, 3)], [255, 216, 255]);
    }
  }
});

test('light and dark themes have matching tokens and legible text', () => {
  const luminance = hex => {
    const c = hex.slice(1).match(/../g).map(v => parseInt(v, 16) / 255)
      .map(n => n <= 0.04045 ? n / 12.92 : ((n + 0.055) / 1.055) ** 2.4);
    return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
  };
  const themes = ['base', 'dark'].map(name => {
    const palette = JSON.parse(readFileSync(new URL(name + '/element/color.json', resources), 'utf8'));
    return Object.fromEntries(palette.color.map(item => [item.name, item.value]));
  });
  assert.deepEqual(Object.keys(themes[0]).sort(), Object.keys(themes[1]).sort());
  for (const theme of themes) {
    for (const [fg, bg] of [['ink', 'canvas'], ['muted', 'canvas'], ['on_primary', 'primary'],
      ['primary', 'tint'], ['ink', 'surface'], ['danger', 'raised']]) {
      const values = [luminance(theme[fg]), luminance(theme[bg])];
      const contrast = (Math.max(...values) + 0.05) / (Math.min(...values) + 0.05);
      assert.ok(contrast >= 4.5, fg + ' on ' + bg + ' = ' + contrast);
    }
  }
});

test('a relative quaternion is invariant under sign changes, resets after long pauses', () => {
  const tilt = new Tilt();
  const pose = new Quaternion(0, Math.sin(0.12), 0, Math.cos(0.12));
  assert.equal(tilt.rotation(identity, time), true);
  assert.equal(tilt.position().x, 0);
  tilt.rotation(pose, time + 30_000_000);
  const before = tilt.position();
  assert.ok(before.x > 0.5);
  tilt.rotation(new Quaternion(0, -pose.y, 0, -pose.w), time + 60_000_000);
  assert.ok(tilt.position().x >= before.x);
  assert.equal(tilt.rotation(new Quaternion(0, 0, 0, 0), time + 90_000_000), false);
  assert.equal(tilt.rotation(pose, time), false);
  tilt.rotation(pose, time * 2);
  assert.equal(tilt.position().x, 0);
  tilt.reset();
  tilt.rotation(pose, time * 3);
  assert.equal(tilt.position().x, 0);
});

test('gyro alone integrates speed, rejects invalid samples and slowly returns to neutral', () => {
  const tilt = new Tilt();
  assert.equal(tilt.gyro(2, NaN, time), false);
  assert.equal(tilt.gyro(0, 0, time), true);
  assert.equal(tilt.gyro(1, 2, time), false);
  for (let n = 1; n <= 10; n++) tilt.gyro(-0.5, 1, time + 20_000_000 * n);
  const moved = tilt.position();
  assert.ok(moved.x > 0.5 && moved.x < 1 && moved.y < -0.2);
  for (let n = 11; n <= 600; n++) tilt.gyro(0.0002, 0.0002, time + 20_000_000 * n);
  assert.ok(Math.abs(tilt.position().x) < 0.001 && Math.abs(tilt.position().y) < 0.001);
});

test('the gallery stays in portrait and rotation about the screen normal does not steer the camera', () => {
  const manifest = JSON.parse(readFileSync(new URL('../module.json5', resources), 'utf8'));
  const entry = manifest.module.abilities.find(a => a.name === manifest.module.mainElement);
  assert.equal(entry.orientation, 'portrait');
  const tilt = new Tilt();
  tilt.rotation(identity, time);
  tilt.rotation(new Quaternion(0, 0, Math.SQRT1_2, Math.SQRT1_2), time + 16_000_000);
  assert.equal(Math.hypot(tilt.position().x, tilt.position().y), 0);
});

test('release has measurable overshoot and settles at 60, 90 and 120 Hz', () => {
  const peaks = [];
  for (const hz of [60, 90, 120]) {
    const spring = new CameraSpring();
    spring.target(0.65, -0.65);
    let peak = 0;
    for (let i = 0; i < hz; i++) {
      spring.step(1 / hz, false);
      peak = Math.max(peak, spring.x);
      assert.ok(Math.abs(spring.x + spring.y) < 1e-6);
    }
    assert.ok(peak > 0.66 && peak < 0.73);
    assert.equal(spring.moving(), false);
    assert.equal(spring.x, 0.65);
    peaks.push(peak);
  }
  assert.ok(Math.max(...peaks) - Math.min(...peaks) < 0.01);
});

test('flicks, dropped frames and pathological inputs never leave the render range', () => {
  const spring = new CameraSpring();
  for (let n = 0; n < 1000; n++) {
    spring.target(Math.sin(n) * 2, Math.cos(n) * 3);
    spring.release(200, -500);
    spring.step(n % 11 ? 1 / 60 : 3, n % 2 === 0);
    assert.ok(Math.abs(spring.x) <= 1 && Math.abs(spring.y) <= 1);
  }
  spring.target(0, 0);
  spring.snap();
  assert.equal(spring.moving(), false);
});
