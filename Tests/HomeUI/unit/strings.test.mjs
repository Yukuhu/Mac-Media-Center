import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { LANGUAGES, STRINGS, t } = await import(js('i18n.js'));

const placeholders = (text) => [...text.matchAll(/\{(\w+)\}/g)].map((match) => match[1]).sort();

test('English and German, English first', () => {
  assert.deepEqual(LANGUAGES, ['en', 'de']);
  assert.ok(Object.isFrozen(STRINGS) && Object.isFrozen(STRINGS.en) && Object.isFrozen(STRINGS.de));
});

test('every language has the same keys and the same placeholders, and no empty string', () => {
  const english = Object.keys(STRINGS.en).sort();
  for (const language of LANGUAGES) {
    const table = STRINGS[language];
    assert.deepEqual(Object.keys(table).sort(), english, language);
    for (const key of english) {
      assert.equal(typeof table[key], 'string', `${language} ${key}`);
      assert.notEqual(table[key].trim(), '', `${language} ${key}`);
      assert.deepEqual(placeholders(table[key]), placeholders(STRINGS.en[key]), `${language} ${key}`);
    }
  }
});

test('German is German', () => {
  assert.equal(t('de', 'nowPlaying.none'), 'Es läuft nichts');
  assert.equal(t('de', 'unreachable.title'), 'Home Control ist nicht erreichbar');
  assert.equal(t('de', 'opens.website', { name: 'YouTube' }), 'Öffnet die Website von YouTube');
});

test('placeholders are filled, and anything missing falls back', () => {
  assert.equal(t('en', 'opens.website', { name: 'DAZN' }), 'Opens the DAZN website');
  // A placeholder without a value stays visible rather than becoming "undefined".
  assert.equal(t('en', 'opens.website'), 'Opens the {name} website');
  // A value is text, never a pattern.
  assert.equal(t('en', 'opens.other', { name: '$& {name}' }), 'Opens $& {name}');
  assert.equal(t('fr', 'nowPlaying.none'), 'Nothing playing');
  assert.equal(t('de', 'no.such.key'), 'no.such.key');
  assert.equal(t('en', 'toString'), 'toString');
});
