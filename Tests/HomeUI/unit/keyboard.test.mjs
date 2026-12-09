import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { LAYOUTS, createKeyboard, echoText, focusedKey, keyRows, moveFocus, pressKey, typeKey } = await import(
  js('keyboard.js')
);

/** Moves focus in turn; each move must do something. */
function walk(state, ...directions) {
  for (const direction of directions) {
    const next = moveFocus(state, direction);
    assert.notEqual(next, null, `${direction} from ${focusedKey(state).id} did nothing`);
    state = next;
  }
  return state;
}

/** Presses the focused key; returns the new state and the effect. */
function press(state) {
  return pressKey(state);
}

/** Types `ids` by moving focus to each key by id and pressing it; returns the state and the inserted text. */
function typeKeys(state, ...ids) {
  let text = '';
  for (const id of ids) {
    state = { ...state, ...positionOf(state, id) };
    const result = pressKey(state);
    state = result.state;
    if (result.effect?.type === 'insert') text += result.effect.text;
  }
  return { state, text };
}

function positionOf(state, id) {
  const rows = keyRows(state);
  for (let row = 0; row < rows.length; row += 1) {
    const col = rows[row].findIndex((key) => key.id === id);
    if (col >= 0) return { row, col, stickyX: null };
  }
  throw new Error(`no key ${id} on ${state.layout} ${state.page}`);
}

test('English and German layouts, each with a letters and a symbols page', () => {
  assert.deepEqual(Object.keys(LAYOUTS), ['en', 'de']);
  for (const layout of Object.keys(LAYOUTS)) {
    for (const page of ['letters', 'symbols']) {
      const rows = keyRows({ ...createKeyboard({ language: layout }), page });
      const widths = rows.map((row) => row.reduce((sum, key) => sum + key.width, 0));
      // Every row of a page is as wide as the others, so the keys line up.
      assert.equal(new Set(widths).size, 1, `${layout} ${page}: ${widths}`);
      assert.equal(widths[0], layout === 'en' ? 10 : 11);
      const ids = rows.flat().map((key) => key.id);
      assert.equal(new Set(ids).size, ids.length, `${layout} ${page} repeats a key`);
      for (const id of ['delete', 'enter', 'done', 'space', 'layout', 'page']) assert.ok(ids.includes(id), id);
    }
  }
  const de = keyRows(createKeyboard({ language: 'de' })).flat().map((key) => key.label);
  for (const label of ['ü', 'ö', 'ä', 'ß', 'z', 'y', '@', '.de']) assert.ok(de.includes(label), label);
  const en = keyRows(createKeyboard({ language: 'en' })).flat().map((key) => key.label);
  for (const label of ['q', 'w', 'e', 'r', 't', 'y', '@', '.com']) assert.ok(en.includes(label), label);
  assert.ok(!en.includes('ü'));
});

test('the keyboard opens in the page’s language, on q', () => {
  assert.equal(createKeyboard({ language: 'de' }).layout, 'de');
  assert.equal(createKeyboard({ language: 'en' }).layout, 'en');
  assert.equal(createKeyboard({ language: 'fr' }).layout, 'en');
  const state = createKeyboard({ language: 'en' });
  assert.equal(focusedKey(state).id, 'char:q');
  assert.equal(state.page, 'letters');
  assert.equal(state.shift, false);
  assert.equal(echoText(state), '');
  assert.ok(Object.isFrozen(state));
});

test('left and right stay in the row, without wrapping', () => {
  let state = createKeyboard({ language: 'en' });
  assert.equal(moveFocus(state, 'left'), null);
  state = walk(state, 'right', 'right');
  assert.equal(focusedKey(state).id, 'char:e');
  for (let i = 0; i < 7; i += 1) state = walk(state, 'right');
  assert.equal(focusedKey(state).id, 'char:p');
  assert.equal(moveFocus(state, 'right'), null);
  assert.equal(moveFocus(state, 'ok'), null);
});

test('up and down keep the column where they started, past wide keys', () => {
  let state = createKeyboard({ language: 'en' });
  assert.equal(focusedKey(walk(state, 'up')).id, 'char:1');
  assert.equal(moveFocus(walk(state, 'up'), 'up'), null);
  state = walk(state, 'down');
  assert.equal(focusedKey(state).id, 'char:a');
  state = walk(state, 'down');
  assert.equal(focusedKey(state).id, 'shift');
  state = walk(state, 'down');
  assert.equal(focusedKey(state).id, 'page');
  assert.equal(moveFocus(state, 'down'), null);

  // From t (column 4) down through v onto Space, and back up to v rather than to whatever sits above Space's middle.
  state = { ...createKeyboard({ language: 'en' }), ...positionOf(createKeyboard({ language: 'en' }), 'char:t') };
  state = walk(state, 'down', 'down');
  assert.equal(focusedKey(state).id, 'char:v');
  state = walk(state, 'down');
  assert.equal(focusedKey(state).id, 'space');
  state = walk(state, 'up');
  assert.equal(focusedKey(state).id, 'char:v');
  // A sideways move starts a new column.
  state = walk(state, 'right', 'down');
  assert.equal(focusedKey(state).id, 'space');
  state = walk(state, 'up', 'up');
  assert.equal(focusedKey(state).id, 'char:h');
});

test('letters type themselves; Shift capitalises the next one only', () => {
  let state = createKeyboard({ language: 'en' });
  let result = typeKeys(state, 'char:h', 'char:i');
  assert.equal(result.text, 'hi');
  state = result.state;
  result = typeKeys(state, 'shift');
  assert.equal(result.state.shift, true);
  assert.equal(keyRows(result.state)[1][0].label, 'Q');
  const labels = keyRows(result.state).flat().map((key) => key.label);
  assert.ok(labels.includes('.com') && labels.includes('.') && labels.includes('@'));
  result = typeKeys(result.state, 'char:a', 'char:b');
  assert.equal(result.text, 'Ab');
  assert.equal(result.state.shift, false);
  // Shift twice is off again.
  result = typeKeys(result.state, 'shift', 'shift', 'char:c');
  assert.equal(result.text, 'c');
  assert.equal(echoText(result.state), 'hiAbc');
});

test('Space, the dot, .com and the symbols page', () => {
  let result = typeKeys(createKeyboard({ language: 'en' }), 'char:a', 'space', 'dot', 'tld');
  assert.equal(result.text, 'a ..com');
  result = typeKeys(result.state, 'page');
  assert.equal(result.state.page, 'symbols');
  assert.equal(keyRows(result.state)[4][0].id, 'page');
  result = typeKeys(result.state, 'char:#', 'char:€', 'page');
  assert.equal(result.text, '#€');
  assert.equal(result.state.page, 'letters');
});

test('the layout key switches between English and German, keeping the place', () => {
  let state = createKeyboard({ language: 'en' });
  state = { ...state, ...positionOf(state, 'layout') };
  assert.equal(focusedKey(state).label, 'DE');
  let result = press(state);
  assert.equal(result.state.layout, 'de');
  assert.equal(result.effect, null);
  assert.equal(focusedKey(result.state).id, 'layout');
  assert.equal(focusedKey(result.state).label, 'EN');
  result = typeKeys(result.state, 'char:ü', 'char:ß', 'tld');
  assert.equal(result.text, 'üß.de');
  // ß has no one-letter capital: Shift leaves it as it is.
  result = typeKeys(result.state, 'shift', 'char:ß');
  assert.equal(result.text, 'ß');
});

test('Delete, Enter and Done are effects for the host', () => {
  let { state } = typeKeys(createKeyboard({ language: 'de' }), 'char:ü', 'char:a');
  state = { ...state, ...positionOf(state, 'delete') };
  let result = press(state);
  assert.deepEqual(result.effect, { type: 'delete' });
  assert.equal(echoText(result.state), 'ü');
  result = press(result.state);
  assert.equal(echoText(result.state), '');
  // Deleting past what was typed here still deletes in the field, which may hold more.
  result = press(result.state);
  assert.deepEqual(result.effect, { type: 'delete' });
  assert.equal(echoText(result.state), '');
  assert.deepEqual(press({ ...state, ...positionOf(state, 'enter') }).effect, { type: 'enter' });
  assert.deepEqual(press({ ...state, ...positionOf(state, 'done') }).effect, { type: 'done' });
});

test('a real keyboard types directly', () => {
  const state = createKeyboard({ language: 'en' });
  assert.deepEqual(typeKey(state, 'x').effect, { type: 'insert', text: 'x' });
  assert.deepEqual(typeKey(state, 'É').effect, { type: 'insert', text: 'É' });
  assert.deepEqual(typeKey(state, ' ').effect, { type: 'insert', text: ' ' });
  assert.deepEqual(typeKey(state, '😀').effect, { type: 'insert', text: '😀' });
  assert.equal(echoText(typeKey(state, 'x').state), 'x');
  assert.deepEqual(typeKey(typeKey(state, 'x').state, 'Backspace').effect, { type: 'delete' });
  for (const key of ['Shift', 'F5', 'Tab', 'Unidentified', 'ArrowLeft', 'Enter', '']) assert.equal(typeKey(state, key), null, key);
});

test('a secret field echoes dots, one per character', () => {
  const state = createKeyboard({ language: 'en', secret: true });
  const result = typeKeys(state, 'char:p', 'char:w', 'tld');
  assert.equal(echoText(result.state), '••••••');
  assert.equal(echoText(typeKey(result.state, '😀').state), '•••••••');
});
