/**
 * A page's side of the state bridge (docs/superpowers/specs/2026-12-09-home-screen-design.md, "The state bridge").
 * In the Mac app the host calls `window.<name>.receive(message)` and the page posts through the `<name>` message
 * handler (`mmcHome` for the home page, `mmcOverlay` for the overlay); in mmc-sim the state arrives as Server-Sent
 * Events and the page posts JSON. Both end in `receive`. Returns `{send}` for the page's own messages, which reach the
 * host in the order they were sent.
 */
export function connectBridge(receive, name = 'mmcHome') {
  const handler = globalThis.webkit?.messageHandlers?.[name];
  if (handler) {
    Object.defineProperty(globalThis, name, {
      value: Object.freeze({ receive: (message) => receive(message) }),
    });
    // postMessage keeps the order of its calls.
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
  // One request at a time: separate requests may reach the server in any order, and typed keys must not.
  let previous = Promise.resolve();
  const send = (message) => {
    const body = JSON.stringify(message);
    previous = previous.then(() =>
      fetch('bridge/messages', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body,
        cache: 'no-store',
      }).catch(() => {}),
    );
  };
  return { send };
}
