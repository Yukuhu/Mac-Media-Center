import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const {
  OPTIONAL_BUTTONS,
  REQUIRED_BUTTONS,
  STEPS,
  displayVerdicts,
  firewallVerdict,
  remoteTest,
  setupAction,
  setupBack,
  setupProgress,
  setupRows,
  setupStartFocus,
  verdict,
} = await import(js('setup.js'));
const { move } = await import(js('focus.js'));

const setup = (fields = {}) => ({ step: 'welcome', pressed: [], homeFrom: [], startAtLogin: true, ...fields });

test('the steps and buttons are the host’s', () => {
  // HomeSetup.Step and SetupButton in Swift.
  assert.deepEqual(STEPS, ['welcome', 'remote', 'network', 'power', 'startAtLogin', 'display', 'homeControl', 'done']);
  assert.deepEqual(REQUIRED_BUTTONS, ['up', 'down', 'left', 'right', 'ok', 'back', 'home']);
  assert.deepEqual(OPTIONAL_BUTTONS, ['menu', 'playPause', 'volume']);
  assert.deepEqual(setupProgress(setup({ step: 'network' })), { step: 3, count: 8 });
});

test('each step has its rows, and the remote test none', () => {
  assert.deepEqual(setupRows(setup()), [
    { id: 'language', items: ['language:en', 'language:de'] },
    { id: 'nav', items: ['next'] },
  ]);
  assert.deepEqual(setupRows(setup({ step: 'remote' })), []);
  for (const step of ['network', 'power', 'display']) {
    assert.deepEqual(setupRows(setup({ step })), [
      { id: 'check', items: ['check'] },
      { id: 'nav', items: ['back', 'next'] },
    ]);
  }
  assert.deepEqual(setupRows(setup({ step: 'startAtLogin' })), [
    { id: 'choice', items: ['startAtLogin:on', 'startAtLogin:off'] },
    { id: 'nav', items: ['back', 'next'] },
  ]);
  assert.deepEqual(setupRows(setup({ step: 'homeControl' })), [{ id: 'nav', items: ['back', 'next'] }]);
  assert.deepEqual(setupRows(setup({ step: 'done' })), [{ id: 'nav', items: ['back', 'finish'] }]);
});

test('focus starts on the language at first, then on Next, and on Finish at the end', () => {
  assert.equal(setupStartFocus(setup(), 'de').item, 'language:de');
  assert.equal(setupStartFocus(setup({ step: 'remote' }), 'en'), null);
  for (const step of ['network', 'power', 'startAtLogin', 'display', 'homeControl']) {
    assert.equal(setupStartFocus(setup({ step }), 'en').item, 'next', step);
  }
  assert.equal(setupStartFocus(setup({ step: 'done' }), 'en').item, 'finish');
  // Up from Next into the choice row lands on the current choice.
  const rows = setupRows(setup({ step: 'startAtLogin', startAtLogin: false }));
  const focus = setupStartFocus(setup({ step: 'startAtLogin', startAtLogin: false }), 'en');
  assert.equal(move(focus, rows, 'up').item, 'startAtLogin:off');
});

test('OK on each item asks the host for what it says', () => {
  for (const action of ['next', 'back', 'check', 'finish']) {
    assert.deepEqual(setupAction(action), { type: 'setup', action });
  }
  assert.deepEqual(setupAction('startAtLogin:on'), { type: 'setup', action: 'startAtLogin', on: true });
  assert.deepEqual(setupAction('startAtLogin:off'), { type: 'setup', action: 'startAtLogin', on: false });
  assert.deepEqual(setupAction('language:de'), { type: 'setLanguage', language: 'de' });
  assert.equal(setupAction('language:fr'), null);
  assert.equal(setupAction('run'), null);
  assert.equal(setupAction(null), null);
});

test('Back asks for the step before, except at the start and during the remote test', () => {
  assert.equal(setupBack(setup()), null);
  assert.equal(setupBack(setup({ step: 'remote' })), null);
  assert.deepEqual(setupBack(setup({ step: 'network' })), { type: 'setup', action: 'back' });
  assert.deepEqual(setupBack(setup({ step: 'done' })), { type: 'setup', action: 'back' });
});

test('the remote test lights what was pressed, is complete with the required buttons, and says how Home works', () => {
  const partial = remoteTest(setup({ step: 'remote', pressed: ['up', 'menu'] }));
  assert.deepEqual(
    partial.buttons.map((button) => [button.id, button.required, button.lit]),
    [
      ['up', true, true],
      ['down', true, false],
      ['left', true, false],
      ['right', true, false],
      ['ok', true, false],
      ['back', true, false],
      ['home', true, false],
      ['menu', false, true],
      ['playPause', false, false],
      ['volume', false, false],
    ],
  );
  assert.equal(partial.complete, false);
  const done = remoteTest(setup({ step: 'remote', pressed: REQUIRED_BUTTONS, homeFrom: ['keyboard'] }));
  assert.equal(done.complete, true);
  assert.deepEqual([done.homeKey, done.homeHeld], [true, false]);
  const controller = remoteTest(setup({ step: 'remote', pressed: [], homeFrom: ['controller'] }));
  assert.deepEqual([controller.homeKey, controller.homeHeld], [false, true]);
});

test('the checks’ verdicts: good, worth changing, or not checked', () => {
  assert.equal(verdict(true), 'good');
  assert.equal(verdict(false), 'warn');
  assert.equal(verdict(null), 'unknown');
  assert.equal(verdict(false, false), 'good');
  assert.equal(verdict(true, false), 'warn');
  assert.deepEqual(
    ['off', 'allowed', 'blocked', 'on', null].map(firewallVerdict),
    ['good', 'good', 'warn', 'unknown', 'unknown'],
  );
});

test('the display is good with one 4K display at 60 Hz or more, with HDR on', () => {
  assert.deepEqual(displayVerdicts({ count: 1, width: 3840, height: 2160, refreshRate: 59.94, hdr: true }), {
    count: 'good',
    resolution: 'good',
    refreshRate: 'good',
    hdr: 'good',
  });
  assert.deepEqual(displayVerdicts({ count: 2, width: 1920, height: 1080, refreshRate: 30, hdr: false }), {
    count: 'warn',
    resolution: 'warn',
    refreshRate: 'warn',
    hdr: 'warn',
  });
  assert.deepEqual(displayVerdicts({ count: 1, width: 5120, height: 2880, refreshRate: null, hdr: null }), {
    count: 'good',
    resolution: 'good',
    refreshRate: 'unknown',
    hdr: 'unknown',
  });
  assert.deepEqual(displayVerdicts(null), {
    count: 'unknown',
    resolution: 'unknown',
    refreshRate: 'unknown',
    hdr: 'unknown',
  });
});
