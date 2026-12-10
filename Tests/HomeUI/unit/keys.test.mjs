import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { claims, commandFor } = await import(js('keys.js'));

const press = (key, modifiers = {}) => commandFor({ key, ctrlKey: false, altKey: false, metaKey: false, ...modifiers });

test('the remote keys become the input router commands of §9.4', () => {
  const expected = {
    ArrowUp: 'up',
    ArrowDown: 'down',
    ArrowLeft: 'left',
    ArrowRight: 'right',
    Enter: 'ok',
    // The host's long OK on the home page.
    Accept: 'okLong',
    Escape: 'back',
    BrowserBack: 'back',
    GoBack: 'back',
    Home: 'home',
    BrowserHome: 'home',
    GoHome: 'home',
    ContextMenu: 'menu',
    Info: 'info',
    MediaPlayPause: 'playPause',
    MediaTrackNext: 'next',
    MediaTrackPrevious: 'previous',
    MediaStop: 'stop',
    MediaRewind: 'rewind',
    MediaFastForward: 'fastForward',
  };
  for (const [key, command] of Object.entries(expected)) assert.equal(press(key), command, key);
});

test('any other key is no command', () => {
  for (const key of ['a', ' ', 'Tab', 'Backspace', 'F5', 'Unidentified', '']) assert.equal(press(key), null, key);
});

test('a key held with Ctrl, Alt or Cmd is left to the browser', () => {
  assert.equal(press('ArrowLeft', { altKey: true }), null);
  assert.equal(press('Enter', { ctrlKey: true }), null);
  assert.equal(press('Home', { metaKey: true }), null);
  assert.equal(press('ArrowLeft', { shiftKey: true }), 'left');
});

test('only navigation keys are kept from the browser', () => {
  const navigation = ['up', 'down', 'left', 'right', 'ok', 'okLong', 'back', 'home'];
  for (const command of navigation) assert.ok(claims(command), command);
  for (const command of ['menu', 'info', 'playPause', 'next']) assert.ok(!claims(command), command);
});

const { hostKey } = await import(js('keys.js'));

test('a host’s key message becomes a keydown for the page it names', () => {
  assert.deepEqual(hostKey({ type: 'key', to: 'home', key: 'ArrowDown', repeat: false }, 'home'), {
    key: 'ArrowDown',
    repeat: false,
  });
  assert.deepEqual(hostKey({ type: 'key', to: 'overlay', key: 'Enter', repeat: true }, 'overlay'), {
    key: 'Enter',
    repeat: true,
  });
  // Another page's key, an unknown key, and anything malformed are not this page's.
  for (const message of [
    { type: 'key', to: 'overlay', key: 'ArrowDown', repeat: false },
    { type: 'key', to: 'home', key: 'a', repeat: false },
    { type: 'key', to: 'home', key: 'Tab', repeat: false },
    { type: 'key', to: 'home', key: 'ArrowDown' },
    { type: 'key', to: 'home', key: 'ArrowDown', repeat: 'no' },
    { type: 'state', to: 'home', key: 'ArrowDown', repeat: false },
    null,
    'key',
  ]) {
    assert.equal(hostKey(message, 'home'), null, JSON.stringify(message));
  }
});
