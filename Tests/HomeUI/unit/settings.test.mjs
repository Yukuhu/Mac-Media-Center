import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const {
  IDLE_CHOICES,
  engineItem,
  fingerprintText,
  homeControlItem,
  settingsAction,
  settingsRemembered,
  settingsRows,
} = await import(js('settings.js'));
const { move, startFocus } = await import(js('focus.js'));

const state = (fields = {}) => ({ language: 'en', paired: true, idleOff: 60, ...fields });

test('the idle choices are the host’s', () => {
  // HomeState.idleOffChoices in Swift.
  assert.deepEqual(IDLE_CHOICES, [0, 15, 30, 60, 120]);
});

test('paired, the first row unpairs; not paired, it explains pairing', () => {
  assert.deepEqual(settingsRows(state()), [
    { id: 'homeControl', items: ['unpair', 'run-setup'] },
    { id: 'language', items: ['language:en', 'language:de'] },
    { id: 'idleOff', items: ['idle:0', 'idle:15', 'idle:30', 'idle:60', 'idle:120'] },
  ]);
  assert.deepEqual(settingsRows(state({ paired: false }))[0], { id: 'homeControl', items: ['pair-help', 'run-setup'] });
  assert.deepEqual(settingsAction('run-setup'), { kind: 'runSetup' });
});

test('each service with a choice has a row of engines, entered at the chosen one', () => {
  const netflix = { id: 'netflix', name: 'Netflix', engines: ['embedded', 'safari'], engine: 'safari' };
  const rows = settingsRows(state({ services: [netflix] }));
  assert.deepEqual(rows.at(-1), { id: 'service:netflix', items: ['engine:netflix:embedded', 'engine:netflix:safari'] });
  assert.equal(engineItem('netflix', 'safari'), 'engine:netflix:safari');
  assert.equal(settingsRemembered(state({ services: [netflix] }))['service:netflix'], 'engine:netflix:safari');
  const focus = move(startFocus(rows, settingsRemembered(state({ services: [netflix] }))), rows, 'down');
  const last = move(move(focus, rows, 'down'), rows, 'down');
  assert.equal(last.item, 'engine:netflix:safari');
  assert.deepEqual(settingsAction('engine:netflix:safari'), {
    kind: 'send',
    message: { type: 'setEngine', id: 'netflix', engine: 'safari' },
  });
  assert.equal(settingsAction('engine:netflix:chromium'), null);
  assert.equal(settingsAction('engine:netflix'), null);
  assert.equal(settingsAction('engine:netflix:safari:x'), null);
});

test('while the pairings cannot be read, the first row restarts, paired or not', () => {
  for (const paired of [true, false]) {
    assert.deepEqual(settingsRows(state({ paired, storeFailed: true }))[0], {
      id: 'homeControl',
      items: ['restart', 'run-setup'],
    });
    assert.equal(homeControlItem(state({ paired, storeFailed: true })), 'restart');
  }
  assert.equal(homeControlItem(state()), 'unpair');
  assert.equal(homeControlItem(state({ paired: false })), 'pair-help');
});

test('focus starts on the first row, and enters a choice row at its current value', () => {
  const de = state({ language: 'de', idleOff: 30 });
  const rows = settingsRows(de);
  let focus = startFocus(rows, settingsRemembered(de));
  assert.equal(focus.item, 'unpair');
  focus = move(focus, rows, 'down');
  assert.equal(focus.item, 'language:de');
  focus = move(focus, rows, 'down');
  assert.equal(focus.item, 'idle:30');
  // An unknown idle time has no current value: the row starts at its first choice.
  const odd = state({ idleOff: null });
  const oddRows = settingsRows(odd);
  const entered = move(move(startFocus(oddRows, settingsRemembered(odd)), oddRows, 'down'), oddRows, 'down');
  assert.equal(entered.item, 'idle:0');
});

test('OK on each item asks for what it says', () => {
  assert.deepEqual(settingsAction('unpair'), { kind: 'confirmUnpair' });
  assert.deepEqual(settingsAction('pair-help'), { kind: 'pairHelp' });
  // At once: a restart loses nothing a confirmation would protect.
  assert.deepEqual(settingsAction('restart'), { kind: 'send', message: { type: 'restart' } });
  assert.deepEqual(settingsAction('language:de'), { kind: 'send', message: { type: 'setLanguage', language: 'de' } });
  assert.deepEqual(settingsAction('idle:120'), { kind: 'send', message: { type: 'setIdleOff', minutes: 120 } });
  assert.equal(settingsAction('idle:45'), null);
  assert.equal(settingsAction('language:fr'), null);
  assert.equal(settingsAction('app:youtube'), null);
  assert.equal(settingsAction(null), null);
});

test('the fingerprint reads in groups of four', () => {
  const hex = 'ab12'.repeat(16);
  assert.equal(fingerprintText(hex), Array(16).fill('AB12').join(' '));
  assert.equal(fingerprintText(null), null);
  assert.equal(fingerprintText('xyz'), null);
  assert.equal(fingerprintText('ab'.repeat(31)), null);
});
