// Runs in the Jellyfin surface before jellyfin-web's own scripts, on every page load
// (docs/superpowers/specs/2026-12-10-jellyfin-design.md, docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md).
//
// - It lays jellyfin-web out for a TV, which the remote moves through. jellyfin-web's layout manager takes a saved
//   `layout` setting first, then the page's `getDefaultLayout()`: the setting is written as `tv` each time, so a layout
//   picked in jellyfin-web's own settings lasts until the next load only, and the default covers storage that cannot be
//   written.
// - It gives jellyfin-web the MMC's Jellyfin device id (`_deviceId2`), the one the MMC signs in with, so that
//   jellyfin-web's requests and its sign-in are one device. The MMC writes the id in place of the null below.
//
// Nothing else of jellyfin-web changes: no NativeShell, whose presence would hand its device profile and supported
// features to this script.
(() => {
  const deviceId = /* MMC_DEVICE_ID */ null;
  window.getDefaultLayout = () => 'tv';
  try {
    window.localStorage.setItem('layout', 'tv');
    if (typeof deviceId === 'string' && /^[0-9a-fA-F-]{1,64}$/.test(deviceId)) {
      window.localStorage.setItem('_deviceId2', deviceId);
    }
  } catch {
    // Storage is off or full: the default above still applies.
  }
})();
