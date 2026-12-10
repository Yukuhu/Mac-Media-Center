import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { TOAST_MS, TOASTS, msToNextSecond, openPrompt, promptKey, readToast, secondsLeft, toastText } = await import(
  js('prompt.js')
);
const { t } = await import(js('i18n.js'));
const { readState } = await import(js('model.js'));

const T0 = 1_000_000;
const asked = { id: 3, host: '10.0.0.7', name: 'Living Room Mac', timeout: 60 };

test('the host’s prompt is read tolerantly', () => {
  const read = (prompt) => readState({ type: 'state', prompt }).prompt;
  assert.deepEqual(read(asked), asked);
  assert.ok(Object.isFrozen(read(asked)));
  assert.deepEqual(read({ ...asked, name: null }), { ...asked, name: null });
  assert.deepEqual(read({ ...asked, name: '' }), { ...asked, name: null });
  assert.equal(read({ ...asked, name: 'x'.repeat(100) }).name.length, 64);
  for (const broken of [null, 'prompt', { ...asked, id: '3' }, { ...asked, id: 1.5 }, { ...asked, id: 0 },
    { ...asked, host: '' }, { ...asked, host: 7 }, { ...asked, timeout: 0 }, { ...asked, timeout: 'x' }]) {
    assert.equal(read(broken), null, JSON.stringify(broken));
  }
});

test('a prompt opens with Allow focused', () => {
  const prompt = openPrompt(asked, T0);
  assert.equal(prompt.id, 3);
  assert.equal(prompt.focused, 'allow');
  assert.equal(prompt.answered, false);
  assert.ok(Object.isFrozen(prompt));
});

test('left and right move between the buttons; OK answers once', () => {
  let { prompt, answer } = promptKey(openPrompt(asked, T0), 'right');
  assert.equal(prompt.focused, 'deny');
  assert.equal(answer, null);
  ({ prompt, answer } = promptKey(prompt, 'right'));
  assert.equal(prompt.focused, 'deny');
  ({ prompt, answer } = promptKey(prompt, 'left'));
  assert.equal(prompt.focused, 'allow');
  ({ prompt, answer } = promptKey(prompt, 'ok'));
  assert.equal(answer, 'accept');
  assert.equal(prompt.answered, true);
  // Answered: nothing more, not even another OK.
  for (const command of ['ok', 'left', 'right', 'back', 'home']) {
    const after = promptKey(prompt, command);
    assert.equal(after.answer, null, command);
    assert.equal(after.prompt, prompt, command);
  }
});

test('OK on Don’t allow, Back and Home decline', () => {
  assert.equal(promptKey(promptKey(openPrompt(asked, T0), 'right').prompt, 'ok').answer, 'decline');
  assert.equal(promptKey(openPrompt(asked, T0), 'back').answer, 'decline');
  assert.equal(promptKey(openPrompt(asked, T0), 'home').answer, 'decline');
});

test('any other key does nothing', () => {
  const prompt = openPrompt(asked, T0);
  for (const command of ['up', 'down', 'menu', 'playPause', null]) {
    assert.deepEqual(promptKey(prompt, command), { prompt, answer: null }, String(command));
  }
});

test('the countdown runs from when the page first saw the prompt', () => {
  const prompt = openPrompt(asked, T0);
  assert.equal(secondsLeft(prompt, T0), 60);
  assert.equal(secondsLeft(prompt, T0 + 1), 60);
  assert.equal(secondsLeft(prompt, T0 + 1_000), 59);
  assert.equal(secondsLeft(prompt, T0 + 59_999), 1);
  assert.equal(secondsLeft(prompt, T0 + 60_000), 0);
  assert.equal(secondsLeft(prompt, T0 + 90_000), 0);
  assert.equal(msToNextSecond(prompt, T0), 1_000);
  assert.equal(msToNextSecond(prompt, T0 + 250), 750);
});

test('toasts last a few seconds, and only known ones show', () => {
  assert.ok(TOAST_MS >= 3_000 && TOAST_MS <= 6_000);
  assert.deepEqual(TOASTS, [
    'paired',
    'pairingFailed',
    'storeFailed',
    'cantPlayHere',
    'playNoAnswer',
    'playUnavailable',
    'playFailed',
  ]);
  assert.equal(readToast({ type: 'toast', toast: 'surprise' }), null);
  assert.equal(readToast(null), null);
  assert.deepEqual(readToast({ type: 'toast', toast: 'paired', code: 'x' }), {
    name: 'paired',
    code: null,
    reason: null,
  });
});

test('a play that failed says why in the page’s words, or in Home Control’s for a code the page does not know', () => {
  const text = (message, language = 'en') => {
    const { key, values } = toastText(readToast({ type: 'toast', toast: 'playFailed', ...message }));
    return t(language, key, values);
  };
  assert.equal(text({ code: 'notFound', reason: 'Item 7 is gone' }), 'Home Control doesn’t have that anymore');
  assert.equal(text({ code: 'notPlayableHere' }), 'Home Control can’t play that on this TV');
  assert.equal(text({ code: 'unreachable' }, 'de'), 'Home Control hat den Dienst nicht erreicht');
  // `failed` is also what the host makes of a code it does not know; Home Control's reason then says more.
  assert.equal(text({ code: 'failed' }), 'Home Control couldn’t play that');
  assert.equal(
    text({ code: 'failed', reason: '  The TV app is closed ' }),
    'Home Control couldn’t play that: The TV app is closed',
  );
  assert.equal(text({ code: 'teleport', reason: '' }), 'Home Control couldn’t play that');
  assert.equal(readToast({ toast: 'playFailed', code: 'failed', reason: 'x'.repeat(500) }).reason.length, 200);
  for (const name of ['cantPlayHere', 'playNoAnswer', 'playUnavailable']) {
    const { key } = toastText(readToast({ toast: name }));
    assert.notEqual(t('en', key), key, name);
    assert.notEqual(t('de', key), t('en', key), name);
  }
});
