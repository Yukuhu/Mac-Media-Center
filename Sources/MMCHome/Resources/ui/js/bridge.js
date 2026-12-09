/**
 * The page's side of the state bridge (docs/superpowers/specs/2026-12-09-home-screen-design.md, "The state bridge").
 * In the Mac app the host calls `window.mmcHome.receive(message)` and the page posts through the `mmcHome` message
 * handler; in mmc-sim the state arrives as Server-Sent Events and the page posts JSON. Both end in `receive`.
 * Returns `{send}` for the page's own messages.
 */
export function connectBridge(receive) {
  const handler = globalThis.webkit?.messageHandlers?.mmcHome;
  if (handler) {
    Object.defineProperty(globalThis, 'mmcHome', {
      value: Object.freeze({ receive: (message) => receive(message) }),
    });
    const send = (message) => handler.postMessage(message);
    send({ type: 'ready', bridge: 1 });
    return { send };
  }
  const events = new EventSource('bridge/events');
  events.addEventListener('message', (event) => {
    let message;
    try {
      message = JSON.parse(event.data);
    } catch {
      return;
    }
    receive(message);
  });
  const send = (message) => {
    fetch('bridge/messages', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(message),
      cache: 'no-store',
    }).catch(() => {});
  };
  return { send };
}
