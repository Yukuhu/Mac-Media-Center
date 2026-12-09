import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { VOLUME_MS, VOLUME_STEPS, litSteps, readVolume, volumeKind } = await import(js('volume.js'));

test('the host’s volume message is read tolerantly', () => {
  const level = readVolume({ type: 'volume', level: 0.5625, muted: false });
  assert.deepEqual(level, { fixed: false, level: 0.5625, muted: false });
  assert.ok(Object.isFrozen(level));
  assert.deepEqual(readVolume({ type: 'volume', level: 0, muted: true }), { fixed: false, level: 0, muted: true });
  assert.deepEqual(readVolume({ type: 'volume', level: 1, muted: false }), { fixed: false, level: 1, muted: false });
  assert.deepEqual(readVolume({ type: 'volume', fixed: true }), { fixed: true });
  for (const broken of [null, 'volume', { type: 'toast', level: 0.5, muted: false }, { type: 'volume' },
    { type: 'volume', fixed: 'yes' }, { type: 'volume', level: 1.5, muted: false },
    { type: 'volume', level: -0.1, muted: false }, { type: 'volume', level: '0.5', muted: false },
    { type: 'volume', level: Number.NaN, muted: false }, { type: 'volume', level: 0.5, muted: 'no' }]) {
    assert.equal(readVolume(broken), null, JSON.stringify(broken));
  }
});

test('the indicator says the level, muted, or that the TV sets the volume', () => {
  assert.equal(volumeKind(readVolume({ type: 'volume', level: 0.5, muted: false })), 'level');
  assert.equal(volumeKind(readVolume({ type: 'volume', level: 0.5, muted: true })), 'muted');
  assert.equal(volumeKind(readVolume({ type: 'volume', fixed: true })), 'fixed');
});

test('the bar lights a step per sixteenth, and none while muted', () => {
  assert.equal(VOLUME_STEPS, 16);
  const lit = (level, muted = false) => litSteps(readVolume({ type: 'volume', level, muted }));
  assert.equal(lit(0), 0);
  assert.equal(lit(0.5625), 9);
  assert.equal(lit(1), 16);
  // A level read from the output lights the nearest step.
  assert.equal(lit(0.53), 8);
  assert.equal(lit(0.5625, true), 0);
  assert.equal(litSteps(readVolume({ type: 'volume', fixed: true })), 0);
});

test('the indicator shows for 2 seconds', () => {
  assert.equal(VOLUME_MS, 2_000);
});
