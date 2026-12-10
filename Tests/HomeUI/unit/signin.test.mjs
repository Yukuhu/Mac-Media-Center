// The Jellyfin sign-in's card in the overlay (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { signInKey, signInScene } = await import(js('signin.js'));
const { SIGN_IN_REASONS, SIGN_IN_STEPS } = await import(js('model.js'));

const card = (step, code = null, reason = null) => ({ step, code, reason });

test('waiting for Home Control, the card shows the code and closes on OK', () => {
  const scene = signInScene(card('waiting', '215946'), 'en');
  assert.equal(scene.title, 'Signing in to Jellyfin');
  assert.deepEqual(scene.lines, ['Home Control is approving the code.']);
  assert.equal(scene.code, '215946');
  assert.equal(scene.codeLabel, 'Code');
  assert.equal(scene.button, 'Close');
  assert.equal(scene.action, 'cancel');
  assert.equal(signInScene(card('starting'), 'en').code, null);
});

test('when Home Control cannot, the card says why and keeps the code to approve elsewhere', () => {
  const scene = signInScene(card('approveElsewhere', '215946', 'approvalUnsupported'), 'en');
  assert.equal(scene.title, 'Approve the code');
  assert.deepEqual(scene.lines, [
    'Jellyfin doesn’t let Home Control’s sign-in approve codes.',
    'Approve it in a Jellyfin app signed in to your account, under Quick Connect.',
  ]);
  assert.equal(scene.code, '215946');
  // Without a reason, only what to do.
  assert.equal(signInScene(card('approveElsewhere', '215946'), 'en').lines.length, 1);
});

test('a failed sign-in says why, shows no code, and OK tries again', () => {
  const scene = signInScene(card('failed', null, 'expired'), 'de');
  assert.equal(scene.title, 'Anmeldung bei Jellyfin fehlgeschlagen');
  assert.equal(scene.lines[0], 'Der Code ist abgelaufen.');
  assert.equal(scene.code, null);
  assert.equal(scene.button, 'Erneut versuchen');
  assert.equal(scene.action, 'retry');
});

test('every step and reason has its words in both languages', () => {
  for (const language of ['en', 'de']) {
    for (const step of SIGN_IN_STEPS) {
      for (const reason of [null, ...SIGN_IN_REASONS]) {
        const scene = signInScene(card(step, '1', reason), language);
        for (const text of [scene.title, scene.button, scene.codeLabel, ...scene.lines]) {
          assert.ok(typeof text === 'string' && text !== '' && !text.startsWith('signIn.'), `${language} ${step} ${reason}`);
        }
      }
    }
  }
});

test('OK sends the button’s action, Back and Home close, other keys do nothing', () => {
  assert.deepEqual(signInKey(card('waiting', '1'), 'ok'), { type: 'jellyfinSignIn', action: 'cancel' });
  assert.deepEqual(signInKey(card('failed'), 'ok'), { type: 'jellyfinSignIn', action: 'retry' });
  for (const command of ['back', 'home']) {
    assert.deepEqual(signInKey(card('failed'), command), { type: 'jellyfinSignIn', action: 'cancel' });
  }
  for (const command of ['up', 'down', 'left', 'right', 'menu', null]) {
    assert.equal(signInKey(card('waiting', '1'), command), null, String(command));
  }
});
