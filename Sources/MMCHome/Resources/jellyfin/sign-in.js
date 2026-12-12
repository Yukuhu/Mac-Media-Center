// Signs jellyfin-web in with credentials the MMC got through Quick Connect
// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md): writes the server's entry into the sign-ins
// jellyfin-web keeps (`jellyfin_credentials`), as it keeps them after a typed sign-in, in place of any older entry for
// the same server. The MMC then loads the page again. It is called with the entry as its argument, never as source
// text, and returns whether the entry was written.
//
// The jellyfin-web running in this page read the sign-ins once, when the page started, and writes its copy back whole
// whenever it updates it: as its first connection to the server ends, for one, which can come after this script. That
// copy has no token, and would overwrite the entry before the page loads again. So from here on this page writes and
// removes no sign-ins but this script's: the page is about to be replaced, and the next one reads the entry afresh.
// Storage's methods are its prototype's (`Storage.prototype`): setting them on `localStorage` itself would store an
// item instead.
(entry) => {
  const key = 'jellyfin_credentials';
  const storage = window.localStorage;
  const prototype = Object.getPrototypeOf(storage);
  const kept = Symbol.for('mmc.jellyfin.storage');
  // The storage's own methods, kept by an earlier call in this page.
  const own = prototype[kept] ?? { setItem: prototype.setItem, removeItem: prototype.removeItem };
  let saved;
  try {
    saved = JSON.parse(storage.getItem(key) ?? '{}');
  } catch {
    saved = {};
  }
  if (saved === null || typeof saved !== 'object' || Array.isArray(saved)) saved = {};
  const servers = Array.isArray(saved.Servers) ? saved.Servers.filter((server) => server?.Id !== entry.Id) : [];
  servers.unshift({ ...entry, DateLastAccessed: Date.now() });
  try {
    own.setItem.call(storage, key, JSON.stringify({ ...saved, Servers: servers }));
  } catch {
    return false;
  }
  if (!prototype[kept]) {
    Object.defineProperty(prototype, kept, { value: own });
    prototype.setItem = function setItem(name, value) {
      if (this === storage && String(name) === key) return undefined;
      return own.setItem.call(this, name, value);
    };
    prototype.removeItem = function removeItem(name) {
      if (this === storage && String(name) === key) return undefined;
      return own.removeItem.call(this, name);
    };
  }
  return true;
}
