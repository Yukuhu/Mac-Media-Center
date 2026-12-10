// Signs jellyfin-web in with credentials the MMC got through Quick Connect
// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md): writes the server's entry into the sign-ins
// jellyfin-web keeps (`jellyfin_credentials`), as it keeps them after a typed sign-in, in place of any older entry for
// the same server. The MMC then loads the page again. It is called with the entry as its argument, never as source
// text, and returns whether the entry was written.
(entry) => {
  const key = 'jellyfin_credentials';
  let saved;
  try {
    saved = JSON.parse(window.localStorage.getItem(key) ?? '{}');
  } catch {
    saved = {};
  }
  if (saved === null || typeof saved !== 'object' || Array.isArray(saved)) saved = {};
  const servers = Array.isArray(saved.Servers) ? saved.Servers.filter((server) => server?.Id !== entry.Id) : [];
  servers.unshift({ ...entry, DateLastAccessed: Date.now() });
  try {
    window.localStorage.setItem(key, JSON.stringify({ ...saved, Servers: servers }));
    return true;
  } catch {
    return false;
  }
}
