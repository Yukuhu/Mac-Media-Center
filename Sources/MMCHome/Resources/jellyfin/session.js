// Whether the Jellyfin server has a session for this device that its user can control
// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J23): Home Control's own question before it
// plays to the Mac. jellyfin-web can lose its session for good, after a restart of the server for one, and shows
// nothing of it. It is called with the server's address and id, the user's id and the MMC's Jellyfin device, and
// answers with one word:
// - `live`: the server lists a session of the device;
// - `none`: it lists none, or refuses the token;
// - `unknown`: it does not answer in time, answers anything else, or this page holds no token for the server and user.
//
// The token jellyfin-web keeps goes to the server it belongs to and nowhere else: a page on another origin asks
// nothing, and a redirect is not followed. It is never part of the answer. Ids compare as Jellyfin writes them, with or
// without dashes, in either case.
async (serverUrl, serverId, userId, deviceId) => {
  const plain = (id) => String(id ?? '').toLowerCase().replaceAll('-', '');
  try {
    const base = serverUrl.replace(/\/+$/, '');
    if (new URL(base).origin !== window.location.origin) return 'unknown';
    const saved = JSON.parse(window.localStorage.getItem('jellyfin_credentials') ?? '{}');
    const servers = Array.isArray(saved?.Servers) ? saved.Servers : [];
    const token = servers.find(
      (server) =>
        plain(server?.Id) === plain(serverId) &&
        plain(server?.UserId) === plain(userId) &&
        typeof server?.AccessToken === 'string' &&
        server.AccessToken !== '',
    )?.AccessToken;
    if (token === undefined) return 'unknown';
    const query = new URLSearchParams({ controllableByUserId: userId, deviceId });
    const response = await fetch(`${base}/Sessions?${query}`, {
      headers: { Authorization: `MediaBrowser Token="${encodeURIComponent(token)}"` },
      cache: 'no-store',
      redirect: 'error',
      signal: AbortSignal.timeout(1500),
    });
    if (response.status === 401 || response.status === 403) return 'none';
    if (!response.ok) return 'unknown';
    const sessions = await response.json();
    if (!Array.isArray(sessions)) return 'unknown';
    return sessions.some((session) => plain(session?.DeviceId) === plain(deviceId)) ? 'live' : 'none';
  } catch {
    // The server is away, or the storage or the answer cannot be read.
    return 'unknown';
  }
}
