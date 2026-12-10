// Tells the MMC when media starts playing in jellyfin-web, so that what Home Control plays to the Mac shows on the TV
// (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md). The Mac runs it in a content world of its own, at
// every load: jellyfin-web's scripts can neither reach its message handler nor change it. Only the browser's own
// `playing` events count, for media that plays: an event a page makes up is not playback.
(() => {
  const handler = window.webkit?.messageHandlers?.mmcPlayback;
  if (!handler) return;
  document.addEventListener(
    'playing',
    (event) => {
      const media = event.target;
      if (!event.isTrusted || !(media instanceof HTMLMediaElement) || media.paused) return;
      handler.postMessage('playing');
    },
    // `playing` does not bubble: the document hears it on its way down.
    true,
  );
})();
