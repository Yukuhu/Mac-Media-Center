import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const {
  ANSWER_WAIT_MS,
  ARM_MS,
  TOAST_MS,
  TOASTS,
  isAnswered,
  isArmed,
  msToNextDraw,
  msToNextSecond,
  openPrompt,
  promptFor,
  promptKey,
  readToast,
  secondsLeft,
  toastText,
} = await import(js('prompt.js'));
const { t } = await import(js('i18n.js'));
const { readState } = await import(js('model.js'));

const T0 = 1_000_000;
/** When a prompt opened at T0 first takes OK. */
const ARMED = T0 + 1_000;
const asked = { id: 3, host: '10.0.0.7', name: 'Living Room Mac', timeout: 60 };

/** Expects `command` at `now` (a held key's with `repeat`) to leave `prompt` as it is, and answer nothing. */
function expectIgnored(prompt, command, now, repeat = false) {
  assert.deepEqual(promptKey(prompt, command, now, repeat), { prompt, answer: null }, `${command} at T0 + ${now - T0}`);
}

test('the host’s prompt is read tolerantly', () => {
  const read = (prompt) => readState({ type: 'state', prompt }).prompt;
  // Without an arm, as from an older host, it is the first, for ARM_MS.
  const first = { ...asked, arm: 0, armMs: ARM_MS };
  assert.deepEqual(read(asked), first);
  assert.ok(Object.isFrozen(read(asked)));
  assert.deepEqual(read({ ...asked, name: null }), { ...first, name: null });
  assert.deepEqual(read({ ...asked, name: '' }), { ...first, name: null });
  assert.equal(read({ ...asked, name: 'x'.repeat(100) }).name.length, 64);
  for (const broken of [null, 'prompt', { ...asked, id: '3' }, { ...asked, id: 1.5 }, { ...asked, id: 0 },
    { ...asked, host: '' }, { ...asked, host: 7 }, { ...asked, timeout: 0 }, { ...asked, timeout: 'x' }]) {
    assert.equal(read(broken), null, JSON.stringify(broken));
  }
  assert.deepEqual(read({ ...asked, arm: 2, armMs: 5_000 }), { ...asked, arm: 2, armMs: 5_000 });
  // An arm or a length that makes no sense reads as the first arm's, and the prompt still shows.
  for (const arm of [-1, 1.5, '2', null, Number.MAX_SAFE_INTEGER + 1]) {
    assert.equal(read({ ...asked, arm }).arm, 0, String(arm));
  }
  for (const armMs of [0, -1, 1.5, '5000', null, 60_001]) {
    assert.equal(read({ ...asked, armMs }).armMs, ARM_MS, String(armMs));
  }
  assert.equal(read({ ...asked, armMs: 60_000 }).armMs, 60_000);
});

test('a prompt opens with Allow focused, unanswered, and takes OK 1 s later', () => {
  const prompt = openPrompt(asked, T0);
  assert.equal(prompt.id, 3);
  assert.equal(prompt.focused, 'allow');
  assert.equal(isAnswered(prompt, T0), false);
  assert.ok(Object.isFrozen(prompt));
  assert.equal(ARM_MS, 1_000);
  assert.equal(isArmed(prompt, T0), false);
  assert.equal(isArmed(prompt, ARMED - 1), false);
  assert.equal(isArmed(prompt, ARMED), true);
});

test('a new prompt’s first arm is as long as the host says, ARM_MS only for a host that says nothing', () => {
  // A prompt that opens just after the screen turned on has the rest of the host's longer arm (P10).
  const read = (fields) => readState({ type: 'state', prompt: { ...asked, ...fields } }).prompt;
  const longer = promptFor(null, read({ arm: 0, armMs: 4_000 }), T0);
  assert.equal(longer.arm, 0);
  assert.equal(longer.armMs, 4_000);
  for (const now of [T0, ARMED, T0 + 3_999]) expectIgnored(longer, 'ok', now);
  assert.equal(msToNextDraw(longer, T0 + 3_500), 500);
  assert.equal(promptKey(longer, 'ok', T0 + 4_000).answer, 'accept');
  // The host's usual first arm is ARM_MS's second; without one the page takes its own.
  for (const fields of [{ arm: 0, armMs: 1_000 }, {}]) {
    const usual = promptFor(null, read(fields), T0);
    assert.equal(usual.armMs, ARM_MS, JSON.stringify(fields));
    expectIgnored(usual, 'ok', ARMED - 1);
    assert.equal(promptKey(usual, 'ok', ARMED).answer, 'accept');
  }
});

test('left and right move between the buttons; OK answers once', () => {
  let { prompt, answer } = promptKey(openPrompt(asked, T0), 'right', ARMED);
  assert.equal(prompt.focused, 'deny');
  assert.equal(answer, null);
  ({ prompt, answer } = promptKey(prompt, 'right', ARMED));
  assert.equal(prompt.focused, 'deny');
  ({ prompt, answer } = promptKey(prompt, 'left', ARMED));
  assert.equal(prompt.focused, 'allow');
  ({ prompt, answer } = promptKey(prompt, 'ok', ARMED));
  assert.equal(answer, 'accept');
  assert.equal(isAnswered(prompt, ARMED), true);
  // Answered: nothing more, not even another OK, while the host closes the prompt.
  for (const command of ['ok', 'left', 'right', 'back', 'home']) {
    expectIgnored(prompt, command, ARMED);
    expectIgnored(prompt, command, ARMED + ANSWER_WAIT_MS - 1);
  }
});

test('OK on Don’t allow, Back and Home decline', () => {
  assert.equal(promptKey(promptKey(openPrompt(asked, T0), 'right', T0).prompt, 'ok', ARMED).answer, 'decline');
  assert.equal(promptKey(openPrompt(asked, T0), 'back', ARMED).answer, 'decline');
  assert.equal(promptKey(openPrompt(asked, T0), 'home', ARMED).answer, 'decline');
});

test('any other key does nothing', () => {
  const prompt = openPrompt(asked, T0);
  for (const command of ['up', 'down', 'menu', 'playPause', 'okLong', null]) {
    expectIgnored(prompt, command, T0);
    expectIgnored(prompt, command, ARMED);
  }
});

test('OK does nothing for 1 s after a prompt shows, whichever button has focus', () => {
  const onAllow = openPrompt(asked, T0);
  const onDeny = promptKey(onAllow, 'right', T0).prompt;
  for (const now of [T0, T0 + 500, ARMED - 1]) {
    expectIgnored(onAllow, 'ok', now);
    expectIgnored(onDeny, 'ok', now);
  }
  assert.equal(promptKey(onAllow, 'ok', ARMED).answer, 'accept');
  assert.equal(promptKey(onDeny, 'ok', ARMED).answer, 'decline');
  assert.equal(promptKey(onAllow, 'ok', ARMED + 30_000).answer, 'accept');
});

test('the arrows, Back and Home work at once', () => {
  const prompt = openPrompt(asked, T0);
  const right = promptKey(prompt, 'right', T0);
  assert.deepEqual([right.prompt.focused, right.answer], ['deny', null]);
  const left = promptKey(right.prompt, 'left', T0);
  assert.deepEqual([left.prompt.focused, left.answer], ['allow', null]);
  assert.equal(promptKey(prompt, 'back', T0).answer, 'decline');
  assert.equal(promptKey(prompt, 'home', T0).answer, 'decline');
});

test('a held OK that began before the prompt took OK never answers it; a new press does', () => {
  const prompt = openPrompt(asked, T0);
  // A held key's first press, too soon. (Home Control's long OK never reaches the prompt: the host's router drops it,
  // InputRouterTests' aLongOKNeverAnswersThePairingPrompt.)
  expectIgnored(prompt, 'ok', T0 + 500);
  // Its repeats, before and after the prompt takes OK.
  for (const now of [T0 + 900, ARMED, ARMED + 2_000]) expectIgnored(prompt, 'ok', now, true);
  // Let go and pressed again.
  assert.equal(promptKey(prompt, 'ok', ARMED + 2_000).answer, 'accept');
});

test('state pushes for the same prompt keep its time; a new prompt starts its own', () => {
  let shown = promptFor(null, asked, T0);
  assert.deepEqual(shown, openPrompt(asked, T0));
  // The host pushes its state every 500 ms, as when Home Control's link or the feed changes.
  for (let now = T0 + 500; now < ARMED; now += 500) {
    const pushed = promptFor(shown, readState({ type: 'state', prompt: asked }).prompt, now);
    assert.equal(pushed, shown, `the push at T0 + ${now - T0}`);
    shown = pushed;
    expectIgnored(shown, 'ok', now);
  }
  assert.equal(promptFor(shown, asked, ARMED), shown);
  assert.equal(promptKey(shown, 'ok', ARMED).answer, 'accept');

  // Another prompt, as when the first went and a new one came: its own second.
  const next = promptFor(shown, { ...asked, id: 4 }, ARMED + 500);
  assert.equal(next.id, 4);
  assert.equal(next.focused, 'allow');
  expectIgnored(next, 'ok', ARMED + 500);
  expectIgnored(next, 'ok', ARMED + 1_499);
  assert.equal(promptKey(next, 'ok', ARMED + 1_500).answer, 'accept');
  assert.equal(promptFor(next, null, ARMED + 1_500), null);
});

test('a prompt without an arm, as from an older host, arms once, for a second', () => {
  const shown = promptFor(null, asked, T0);
  assert.equal(shown.arm, 0);
  assert.equal(shown.armMs, ARM_MS);
  assert.equal(promptFor(shown, asked, T0 + 500), shown);
  assert.equal(promptFor(shown, readState({ type: 'state', prompt: asked }).prompt, T0 + 600), shown);
  expectIgnored(shown, 'ok', ARMED - 1);
  assert.equal(promptKey(shown, 'ok', ARMED).answer, 'accept');
});

test('a new arm for the same prompt starts the arm again, for its own length, and keeps the countdown and focus', () => {
  const read = (fields) => readState({ type: 'state', prompt: { ...asked, ...fields } }).prompt;
  let shown = promptFor(null, read({}), T0);
  shown = promptKey(shown, 'right', T0 + 200).prompt;
  // Long after, the host says nobody could see the prompt until now, as when the screen turned on: a longer arm, from
  // when the page sees it.
  const seen = T0 + 30_250;
  const again = promptFor(shown, read({ arm: 1, armMs: 5_000 }), seen);
  assert.notEqual(again, shown);
  assert.ok(Object.isFrozen(again));
  assert.equal(again.id, asked.id);
  assert.equal(again.focused, 'deny');
  assert.equal(again.shownAt, T0);
  assert.equal(secondsLeft(again, seen), secondsLeft(shown, seen));
  assert.equal(isArmed(again, seen), false);
  for (const now of [seen, seen + 4_999]) expectIgnored(again, 'ok', now);
  // The arrows, Back and Home still work at once.
  assert.equal(promptKey(again, 'left', seen).prompt.focused, 'allow');
  assert.equal(promptKey(again, 'back', seen).answer, 'decline');
  assert.equal(promptKey(again, 'home', seen).answer, 'decline');
  // Drawn again when the arm ends, between two seconds of the countdown.
  assert.equal(msToNextDraw(again, seen + 4_800), 200);
  assert.equal(isArmed(again, seen + 5_000), true);
  assert.equal(promptKey(again, 'ok', seen + 5_000).answer, 'decline');
  // Pushes of the same arm keep it as it is.
  assert.equal(promptFor(again, read({ arm: 1, armMs: 5_000 }), seen + 1_000), again);
  // Another arm, for its own length.
  const third = promptFor(again, read({ arm: 2, armMs: 1_000 }), seen + 2_000);
  assert.equal(third.focused, 'deny');
  expectIgnored(third, 'ok', seen + 2_999);
  assert.equal(promptKey(third, 'ok', seen + 3_000).answer, 'decline');
});

test('an answer sent before a new arm still holds the keys; the new arm runs from when the page sees it', () => {
  // OK as the screen turns on, just before the page hears of the longer arm: the host keeps the Allow out.
  const sent = ARMED + 20_000;
  const { prompt: answered, answer } = promptKey(openPrompt(asked, T0), 'ok', sent);
  assert.equal(answer, 'accept');
  const seen = sent + 10;
  const again = promptFor(answered, { ...asked, arm: 1, armMs: 5_000 }, seen);
  assert.equal(again.answeredAt, sent);
  for (const command of ['ok', 'left', 'right', 'back', 'home']) {
    expectIgnored(again, command, seen);
    expectIgnored(again, command, sent + ANSWER_WAIT_MS - 1);
  }
  // Once the answer lets go of the keys, the arrows work, and OK waits for the new arm's end.
  const free = sent + ANSWER_WAIT_MS;
  assert.equal(promptKey(again, 'right', free).prompt.focused, 'deny');
  expectIgnored(again, 'ok', free);
  expectIgnored(again, 'ok', seen + 4_999);
  assert.equal(promptKey(again, 'ok', seen + 5_000).answer, 'accept');
});

test('an answer the host did not take frees the keys after 1 s, without starting the prompt’s time again', () => {
  // As when the host took the Allow for too early and kept the prompt open.
  const { prompt } = promptKey(openPrompt(asked, T0), 'ok', ARMED);
  assert.equal(ANSWER_WAIT_MS, 1_000);
  expectIgnored(prompt, 'ok', ARMED + ANSWER_WAIT_MS - 1);
  assert.equal(isAnswered(prompt, ARMED + ANSWER_WAIT_MS - 1), true);
  const free = ARMED + ANSWER_WAIT_MS;
  assert.equal(isAnswered(prompt, free), false);
  assert.equal(promptKey(prompt, 'ok', free).answer, 'accept');
  const onDeny = promptKey(prompt, 'right', free);
  assert.deepEqual([onDeny.prompt.focused, onDeny.answer], ['deny', null]);
  assert.equal(promptKey(onDeny.prompt, 'ok', free).answer, 'decline');
  assert.equal(promptKey(prompt, 'back', free).answer, 'decline');
});

test('the prompt is drawn again when its second, its arm time or its wait for the host ends', () => {
  const prompt = openPrompt(asked, T0);
  assert.equal(msToNextDraw(prompt, T0), 1_000);
  assert.equal(msToNextDraw(prompt, T0 + 250), 750);
  assert.equal(msToNextDraw(prompt, ARMED - 1), 1);
  assert.equal(msToNextDraw(prompt, ARMED), 1_000);
  // Answered between two seconds: the keys are free again before the next second.
  const { prompt: answered } = promptKey(prompt, 'ok', T0 + 1_200);
  assert.equal(msToNextDraw(answered, T0 + 1_200), 800);
  assert.equal(msToNextDraw(answered, T0 + 2_000), 200);
  assert.equal(msToNextDraw(answered, T0 + 2_200), 800);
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
    'jellyfinDidNotStart',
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
  for (const name of ['cantPlayHere', 'playNoAnswer', 'playUnavailable', 'jellyfinDidNotStart']) {
    const { key } = toastText(readToast({ toast: name }));
    assert.notEqual(t('en', key), key, name);
    assert.notEqual(t('de', key), t('en', key), name);
  }
  // Home Control said it plays through Jellyfin's session, and Jellyfin did not start (design §12.2).
  assert.equal(t('en', toastText(readToast({ toast: 'jellyfinDidNotStart' })).key), 'Jellyfin didn’t start');
});
