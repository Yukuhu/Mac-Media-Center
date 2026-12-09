import assert from 'node:assert/strict';
import { test } from 'node:test';
import { js } from './ui.mjs';

const { clockText, msToNextMinute } = await import(js('clock.js'));

// Local times: the clock shows the Mac's own time zone. Intl may put a narrow no-break space before AM and PM.
const morning = new Date(2026, 11, 9, 7, 5);
const evening = new Date(2026, 11, 9, 19, 5);
const plain = (text) => text.replace(/\s/gu, ' ');

test('the 24-hour clock has two-digit hours in both languages', () => {
  assert.equal(clockText(morning, 'en', '24h'), '07:05');
  assert.equal(clockText(evening, 'en', '24h'), '19:05');
  assert.equal(clockText(morning, 'de', '24h'), '07:05');
  assert.equal(clockText(new Date(2026, 11, 9, 0, 0), 'de', '24h'), '00:00');
});

test('the 12-hour clock shows AM and PM', () => {
  assert.equal(plain(clockText(morning, 'en', '12h')), '7:05 AM');
  assert.equal(plain(clockText(evening, 'en', '12h')), '7:05 PM');
  assert.equal(plain(clockText(new Date(2026, 11, 9, 0, 30), 'en', '12h')), '12:30 AM');
});

test('the clock is redrawn at the start of each minute', () => {
  assert.equal(msToNextMinute(new Date(Date.UTC(2026, 11, 9, 7, 5, 30, 250))), 29_750);
  assert.equal(msToNextMinute(new Date(Date.UTC(2026, 11, 9, 7, 5, 59, 999))), 1);
  assert.equal(msToNextMinute(new Date(Date.UTC(2026, 11, 9, 7, 5, 0, 0))), 60_000);
});
