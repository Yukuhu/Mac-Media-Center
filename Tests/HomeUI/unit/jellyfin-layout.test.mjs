// The Jellyfin surface's script (Sources/MMCHome/Resources/jellyfin/tv-layout.js), run as WebKit runs it before
// jellyfin-web, and read as jellyfin-web's layout manager reads it when it starts: the saved `layout` setting first,
// then the page's `getDefaultLayout()`, then its own default.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const script = readFileSync(
  new URL('../../../Sources/MMCHome/Resources/jellyfin/tv-layout.js', import.meta.url),
  'utf8',
);

/** A page's global object with `localStorage`; `failing` storage throws on every call, as a full or blocked one does. */
function page({ saved = null, failing = false } = {}) {
  const items = new Map(saved === null ? [] : [['layout', saved]]);
  const storage = {
    getItem: (key) => {
      if (failing) throw new Error('SecurityError');
      return items.get(key) ?? null;
    },
    setItem: (key, value) => {
      if (failing) throw new Error('QuotaExceededError');
      items.set(key, String(value));
    },
  };
  const context = vm.createContext({ localStorage: storage });
  context.window = context;
  return context;
}

/** jellyfin-web's choice (LayoutManager.init): a known saved layout, else the page's default, else its own. */
function layoutOf(context) {
  let saved = null;
  try {
    saved = context.localStorage.getItem('layout');
  } catch {
    saved = null;
  }
  const known = ['auto', 'desktop', 'desktop-legacy', 'modern', 'mobile', 'mobile-legacy', 'tv'];
  if (saved !== null && known.includes(saved)) return saved;
  return typeof context.getDefaultLayout === 'function' ? context.getDefaultLayout() : 'modern';
}

test('jellyfin-web is laid out for a TV, whatever was saved before', () => {
  for (const saved of [null, 'desktop', 'mobile', 'tv', 'unknown']) {
    const context = page({ saved });
    vm.runInContext(script, context);
    assert.equal(context.localStorage.getItem('layout'), 'tv', `saved ${saved}`);
    assert.equal(layoutOf(context), 'tv', `saved ${saved}`);
  }
});

test('storage that cannot be written still leaves the TV layout as the default', () => {
  const context = page({ failing: true });
  assert.doesNotThrow(() => vm.runInContext(script, context));
  assert.equal(layoutOf(context), 'tv');
});

test('the script installs no NativeShell, which would take over jellyfin-web’s device profile', () => {
  const context = page();
  vm.runInContext(script, context);
  assert.equal(context.NativeShell, undefined);
  assert.deepEqual(Object.keys(context).sort(), ['getDefaultLayout', 'localStorage', 'window']);
});
