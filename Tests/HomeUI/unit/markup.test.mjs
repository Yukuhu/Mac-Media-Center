// Titles from web pages and words from Home Control go into the home screen and the overlay as text, never as markup
// (design §15): no module of the page may use an API that reads a string as HTML.
import assert from 'node:assert/strict';
import { readFile, readdir } from 'node:fs/promises';
import { test } from 'node:test';
import { UI } from './ui.mjs';

/** The APIs that read a string as HTML. */
const BANNED = ['innerHTML', 'outerHTML', 'insertAdjacentHTML', 'document.write', 'createContextualFragment'];

/**
 * `source` without its comments. Strings and template literals are kept whole, so that a `//` or `/*` in one starts no
 * comment, and a banned name spelt in one still counts.
 */
function withoutComments(source) {
  let code = '';
  let i = 0;
  while (i < source.length) {
    const two = source.slice(i, i + 2);
    if (two === '//') {
      const end = source.indexOf('\n', i);
      i = end < 0 ? source.length : end;
    } else if (two === '/*') {
      const end = source.indexOf('*/', i + 2);
      i = end < 0 ? source.length : end + 2;
      code += ' ';
    } else if (["'", '"', '`'].includes(source[i])) {
      const quote = source[i];
      const start = i;
      i += 1;
      while (i < source.length && source[i] !== quote) i += source[i] === '\\' ? 2 : 1;
      i += 1;
      code += source.slice(start, i);
    } else {
      code += source[i];
      i += 1;
    }
  }
  return code;
}

/** The banned names `source` uses outside its comments. */
const bannedIn = (source) => BANNED.filter((name) => withoutComments(source).includes(name));

test('the check finds a banned name in code, and none in a comment', () => {
  assert.deepEqual(bannedIn('node.innerHTML = text;'), ['innerHTML']);
  assert.deepEqual(bannedIn('// node.innerHTML = text;\n/* node.outerHTML = text; */ node.textContent = text;'), []);
  assert.deepEqual(bannedIn('/**\n * Never document.write(text).\n */\nwrite(text);'), []);
  // A string that looks like a comment's start ends where its quote does.
  assert.deepEqual(bannedIn("const link = 'https://example.test'; node.innerHTML = link;"), ['innerHTML']);
  assert.deepEqual(bannedIn('const open = "/*"; node.outerHTML = open; // */'), ['outerHTML']);
  assert.deepEqual(bannedIn("const it = 'it\\'s // here'; node.insertAdjacentHTML('beforeend', it);"), [
    'insertAdjacentHTML',
  ]);
  assert.deepEqual(bannedIn('const line = `a // b`; document.write(line);'), ['document.write']);
  // Spelt in a string, it still counts: `node['innerHTML']` reads markup too.
  assert.deepEqual(bannedIn("node['innerHTML'] = text; range.createContextualFragment(text);"), [
    'innerHTML',
    'createContextualFragment',
  ]);
});

test('no module of the page reads a string as HTML', async () => {
  const folder = new URL('js/', UI);
  const files = (await readdir(folder, { recursive: true })).filter((name) => name.endsWith('.js')).sort();
  // Every module, the strings' included: a check that read none would pass.
  for (const name of ['main.js', 'render.js', 'overlay.js', 'strings/en.js']) assert.ok(files.includes(name), name);
  const found = [];
  for (const name of files) {
    for (const banned of bannedIn(await readFile(new URL(name, folder), 'utf8'))) found.push(`${name}: ${banned}`);
  }
  assert.deepEqual(found, []);
});
