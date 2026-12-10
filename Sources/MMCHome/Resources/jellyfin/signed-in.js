// Whether jellyfin-web still holds a sign-in for the server and user the MMC signed in as
// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md): someone may have signed out in jellyfin-web. Ids
// compare as Jellyfin writes them, with or without dashes, in either case. It is called with both ids as arguments.
(serverId, userId) => {
  const plain = (id) => String(id ?? '').toLowerCase().replaceAll('-', '');
  let saved;
  try {
    saved = JSON.parse(window.localStorage.getItem('jellyfin_credentials') ?? '{}');
  } catch {
    return false;
  }
  const servers = Array.isArray(saved?.Servers) ? saved.Servers : [];
  return servers.some(
    (server) =>
      plain(server?.Id) === plain(serverId) &&
      plain(server?.UserId) === plain(userId) &&
      typeof server?.AccessToken === 'string' &&
      server.AccessToken !== '',
  );
}
