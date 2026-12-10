// Runs in the Jellyfin surface before jellyfin-web's own scripts, on every page load
// (docs/superpowers/specs/2026-12-10-jellyfin-design.md). jellyfin-web lays itself out for a TV, which the remote
// moves through. Its layout manager takes a saved `layout` setting first, then the page's `getDefaultLayout()`: the
// setting is written as `tv` each time, so a layout picked in jellyfin-web's own settings lasts until the next load
// only, and the default covers storage that cannot be written. Nothing else of jellyfin-web changes: no NativeShell,
// whose presence would hand its device profile and supported features to this script.
(() => {
  window.getDefaultLayout = () => 'tv';
  try {
    window.localStorage.setItem('layout', 'tv');
  } catch {
    // Storage is off or full: the default above still applies.
  }
})();
