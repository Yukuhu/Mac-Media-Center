// The real Jellyfin server these tests run against (scripts/ci/jellyfin-test-server.sh), named in JELLYFIN_TEST_URL,
// JELLYFIN_TEST_USER, JELLYFIN_TEST_PASSWORD and JELLYFIN_TEST_ITEM, and what Home Control and other Jellyfin apps do
// on it: sign in as the user, approve a Quick Connect code, list the devices signed in, play to a session.
import crypto from 'node:crypto';
import { expect } from '@playwright/test';
import { readFileSync } from 'node:fs';

const URL_ = process.env.JELLYFIN_TEST_URL;
const USER = process.env.JELLYFIN_TEST_USER;
const PASSWORD = process.env.JELLYFIN_TEST_PASSWORD;
const ITEM = process.env.JELLYFIN_TEST_ITEM;
if (!URL_ || !USER || !PASSWORD || !ITEM) {
  throw new Error(
    'These tests need a Jellyfin test server: JELLYFIN_TEST_URL, JELLYFIN_TEST_USER, JELLYFIN_TEST_PASSWORD, ' +
      'JELLYFIN_TEST_ITEM',
  );
}

/** The server's base URL, as Home Control names it. */
export const SERVER_URL = URL_;
/** The id of the server's one clip: 20 seconds of VP9 and Opus. */
export const TEST_ITEM = ITEM;

/**
 * The request header Jellyfin reads a client from, as `JellyfinDevice.authorization()` writes it: each value
 * percent-encoded, which leaves the same characters as the Swift code does.
 */
export function authorization({ client = 'MMC tests', device, deviceId, version = '0.0.1', token } = {}) {
  const values = { Client: client, Device: device, DeviceId: deviceId, Version: version, ...(token ? { Token: token } : {}) };
  const fields = Object.entries(values).map(([name, value]) => `${name}="${encodeURIComponent(value)}"`);
  return `MediaBrowser ${fields.join(', ')}`;
}

/** A new device id, as `JellyfinDevice.newID()` makes one: 32 lowercase hex digits. */
export const newDeviceId = () => crypto.randomBytes(16).toString('hex');

/** One request; fails unless the server answers 2xx. Returns the parsed body, or null when there is none. */
async function send(method, path, { body, header }) {
  const response = await fetch(`${SERVER_URL}/${path}`, {
    method,
    headers: { Authorization: header, ...(body === undefined ? {} : { 'Content-Type': 'application/json' }) },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(5_000),
  });
  // Without the query, which can hold a code.
  if (!response.ok) throw new Error(`${method} ${path.split('?')[0]} answered ${response.status}`);
  const text = await response.text();
  return text === '' ? null : JSON.parse(text);
}

/**
 * A Jellyfin app signed in as a user: Home Control by default, which is signed in as the household's user. `userId`,
 * `serverId` and `token` are what it signed in with.
 */
export class JellyfinApp {
  constructor({ device, deviceId, userId, serverId, token }) {
    Object.assign(this, { device, deviceId, userId, serverId, token });
  }

  /** Signs in as `name` with `password`: the test server's user unless told otherwise. */
  static async signIn({ name = USER, password = PASSWORD, device = 'Home Control stand-in' } = {}) {
    const deviceId = newDeviceId();
    const answer = await send('POST', 'Users/AuthenticateByName', {
      body: { Username: name, Pw: password },
      header: authorization({ device, deviceId }),
    });
    return new JellyfinApp({
      device,
      deviceId,
      userId: answer.User.Id,
      serverId: answer.ServerId,
      token: answer.AccessToken,
    });
  }

  get header() {
    return authorization({ device: this.device, deviceId: this.deviceId, token: this.token });
  }

  /** Approves a Quick Connect code as this app's user, under Quick Connect in a signed-in Jellyfin app. */
  approve(code) {
    return send('POST', `QuickConnect/Authorize?code=${encodeURIComponent(code)}`, { header: this.header });
  }

  /** The devices signed in to the server, which an administrator sees: `{id, name, appName, userId}` each. */
  async devices() {
    const answer = await send('GET', 'Devices', { header: this.header });
    return answer.Items.map((item) => ({
      id: item.Id,
      name: item.Name,
      appName: item.AppName,
      userId: item.LastUserId,
    }));
  }

  /**
   * The sessions of the device `deviceId` that this app's user may control, as Home Control finds the MMC's
   * (`/Sessions?controllableByUserId=`): `{id, client, supportsRemoteControl}` each.
   */
  async controllableSessions(deviceId) {
    const answer = await send('GET', `Sessions?controllableByUserId=${encodeURIComponent(this.userId)}`, {
      header: this.header,
    });
    return answer
      .filter((session) => session.DeviceId === deviceId)
      .map((session) => ({
        id: session.Id,
        client: session.Client,
        supportsRemoteControl: session.SupportsRemoteControl,
      }));
  }

  /**
   * Plays `itemId` on the session `sessionId` from `startSeconds`, as Home Control's `PlayNow` does through the
   * server (design §12.2, route `jellyfin-session`).
   */
  play(sessionId, itemId, { startSeconds = 0 } = {}) {
    const ticks = Math.round(startSeconds * 10_000_000);
    return send(
      'POST',
      `Sessions/${sessionId}/Playing?playCommand=PlayNow&itemIds=${itemId}&startPositionTicks=${ticks}`,
      { header: this.header },
    );
  }

  /** Pauses what the session `sessionId` plays, as Home Control's remote does. */
  pause(sessionId) {
    return send('POST', `Sessions/${sessionId}/Playing/Pause`, { header: this.header });
  }

  /** What the session `sessionId` plays, as the server sees it: `{item, paused}`, or null. */
  async playing(sessionId) {
    const answer = await send('GET', 'Sessions', { header: this.header });
    const session = answer.find((each) => each.Id === sessionId);
    if (!session?.NowPlayingItem) return null;
    return { item: session.NowPlayingItem.Id, paused: session.PlayState?.IsPaused === true };
  }

  /** Every session of the device `deviceId`, controllable or not: `{id, client}` each. */
  async sessions(deviceId) {
    const answer = await send('GET', 'Sessions', { header: this.header });
    return answer
      .filter((session) => session.DeviceId === deviceId)
      .map((session) => ({ id: session.Id, client: session.Client }));
  }

  /**
   * Every session of the device `deviceId` as the server keeps it, with what decides whether this app's user may
   * control it: for a test's message when it waited in vain.
   */
  async sessionsInFull(deviceId) {
    const answer = await send('GET', 'Sessions', { header: this.header });
    return answer
      .filter((session) => session.DeviceId === deviceId)
      .map((session) => ({
        id: session.Id,
        client: session.Client,
        device: session.DeviceName,
        version: session.ApplicationVersion,
        userId: session.UserId,
        isActive: session.IsActive,
        lastActivity: session.LastActivityDate,
        supportsRemoteControl: session.SupportsRemoteControl,
        supportsMediaControl: session.Capabilities?.SupportsMediaControl,
        playableMediaTypes: session.PlayableMediaTypes,
      }));
  }

  /** Makes another user, as the administrator does; returns its name and password. */
  async newUser() {
    const name = `guest-${crypto.randomBytes(4).toString('hex')}`;
    const password = crypto.randomBytes(12).toString('hex');
    await send('POST', 'Users/New', { body: { Name: name, Password: password }, header: this.header });
    return { name, password };
  }
}


/**
 * Watches `page` from now on for what jellyfin-web tells the server and the server tells it: its capability reports and
 * playback reports (`/Sessions/Playing`, with their event and whether paused) and their answers, its web sockets
 * opening and closing and the messages the server sends on them (keep-alives left out), and errors on the page. Start
 * it before jellyfin-web loads. `controllable(approver, deviceId)` then waits until the device has one session
 * `approver`'s user may control, as Home Control finds the MMC's, and returns the sessions; when it waits in vain, its
 * error says what the page did and what the server keeps for the device. `explained(error)` adds what was watched to
 * another test's error.
 */
export function watchSession(page) {
  const started = Date.now();
  const events = [];
  // Every line without a token: jellyfin-web puts its token in the socket's and the media's addresses (api_key), which
  // the browser repeats in its console errors.
  const redacted = (what) =>
    String(what)
      .replace(/([?&](?:api_key|ApiKey)=)[^&'"\s]+/gi, '$1…')
      .replace(/(Token=")[^"]*"/g, '$1…"');
  const note = (what) => {
    if (events.length < 400) events.push(`${((Date.now() - started) / 1000).toFixed(1)} s ${redacted(what)}`);
  };
  // jellyfin-web's calls to the server, not its own files under /web/.
  const api = (path) => !path.startsWith('/web/') && path !== '/web';
  // What a playback report says, as jellyfin-web sends it: its event and whether the player is paused.
  const playback = (request) => {
    try {
      const body = JSON.parse(request.postData() ?? '{}');
      return ` ${JSON.stringify({ event: body.EventName, paused: body.IsPaused, at: body.PositionTicks })}`;
    } catch {
      return '';
    }
  };
  // Whether a request carries a token, as jellyfin-web sends it, in a header or, for media, in its address: never the
  // token itself.
  const signed = (request) => {
    const headers = request.headers();
    const authorization = `${headers.authorization ?? ''} ${headers['x-emby-authorization'] ?? ''}`;
    const query = new URL(request.url()).searchParams;
    return (
      /Token="[^"]+"/.test(authorization) ||
      Boolean(headers['x-emby-token'] || headers['x-mediabrowser-token']) ||
      query.has('api_key') ||
      query.has('ApiKey')
    );
  };
  const progress = { sent: 0, answered: 0 };
  page.on('request', (request) => {
    const path = new URL(request.url()).pathname;
    if (!api(path)) return;
    if (path === '/Sessions/Playing/Progress') progress.sent += 1;
    const body = path.startsWith('/Sessions/Playing') ? playback(request) : '';
    note(`${request.method()} ${path}${signed(request) ? '' : ' (no token)'}${body}`);
  });
  page.on('response', (response) => {
    const path = new URL(response.url()).pathname;
    if (!api(path)) return;
    if (path === '/Sessions/Playing/Progress') progress.answered += 1;
    note(`${path} answered ${response.status()}`);
  });
  page.on('requestfailed', (request) => {
    const path = new URL(request.url()).pathname;
    if (path === '/Sessions/Playing/Progress') progress.answered += 1;
    if (api(path)) note(`${path} failed: ${request.failure()?.errorText}`);
  });
  page.on('framenavigated', (frame) => {
    if (frame === page.mainFrame()) note(`at ${new URL(frame.url()).pathname}${new URL(frame.url()).hash}`);
  });
  page.on('console', (message) => {
    if (!['error', 'warning'].includes(message.type())) return;
    note(`console ${message.type()}: ${message.text().slice(0, 160)}`);
  });
  page.on('websocket', (socket) => {
    const path = new URL(socket.url()).pathname;
    note(`web socket ${path} opened`);
    const told = (direction) => ({ payload }) => {
      try {
        const message = JSON.parse(String(payload));
        if (!/KeepAlive/.test(message.MessageType)) {
          note(`${direction} ${message.MessageType} ${JSON.stringify(message.Data ?? null).slice(0, 120)}`);
        }
      } catch {
        // Not JSON: nothing jellyfin-web acts on.
      }
    };
    socket.on('framereceived', told('server sent'));
    socket.on('framesent', told('page sent'));
    socket.on('close', () => note(`web socket ${path} closed`));
    socket.on('socketerror', (error) => note(`web socket ${path} failed: ${error}`));
  });
  page.on('pageerror', (error) => note(`page error: ${error.message}`));
  // Whether jellyfin-web's stored sign-ins still hold a token for a server: never the token itself.
  const stored = () =>
    page
      .evaluate(() => {
        try {
          const saved = JSON.parse(window.localStorage.getItem('jellyfin_credentials') ?? 'null');
          const servers = Array.isArray(saved?.Servers) ? saved.Servers : [];
          return `${servers.length} server(s), ${servers.filter((server) => server?.AccessToken).length} with a token`;
        } catch (error) {
          return `unreadable: ${error}`;
        }
      })
      .catch((error) => `not read: ${error.message}`);
  const report = async () =>
    `The page, since the watch began:\n  ${events.join('\n  ') || '(nothing)'}\n` +
    `jellyfin-web's stored sign-ins now: ${await stored()}`;
  const explained = async (error) => {
    error.message = `${error.message}\n${await report()}`;
    return error;
  };
  return {
    explained,
    /**
     * Waits until jellyfin-web has had a playback progress report answered and has none on its way. jellyfin-web 12.4
     * merges a report made while another is on its way into that one, and so drops it: a pause then never reaches the
     * server. Its next report comes 10 s after the last, so a step taken now has that long without one.
     */
    async noProgressReportOnItsWay({ timeout = 10_000 } = {}) {
      await expect
        .poll(() => progress.answered >= 1 && progress.answered === progress.sent, {
          timeout,
          message: 'a progress report answered and none on its way',
        })
        .toBe(true)
        .catch(async (error) => {
          error.message = `${error.message}\nProgress reports: ${progress.sent} sent, ${progress.answered} answered`;
          throw await explained(error);
        });
    },
    async controllable(approver, deviceId, { timeout = 10_000 } = {}) {
      const deadline = Date.now() + timeout;
      for (;;) {
        const sessions = await approver.controllableSessions(deviceId);
        if (sessions.length > 0) return sessions;
        if (Date.now() >= deadline) break;
        await new Promise((resolve) => setTimeout(resolve, 250));
      }
      const kept = await approver.sessionsInFull(deviceId);
      throw new Error(
        `No session of the device that Home Control may control after ${timeout / 1000} s.\n${await report()}\n` +
          `The server's sessions of the device:\n  ${JSON.stringify(kept, null, 2).replaceAll('\n', '\n  ')}`,
      );
    },
  };
}

/**
 * Leaves the page after a test, for `test.afterEach`. Once in eight CI jobs, Jellyfin 12.4's server ended itself
 * ("Unhandled Exception", a WebSocketException for a socket closed without its closing handshake, then an
 * ObjectDisposedException) as Playwright closed a page holding jellyfin-web's socket, and every later test found no
 * server. Leaving the page first closes the socket as a browser does on leaving a page, handshake and all.
 */
export async function leaveJellyfin({ page }) {
  await page.goto('about:blank').catch(() => {});
}

/** The client the MMC's sign-in names: jellyfin-web's own (`JellyfinDevice.client`). */
export const MMC_CLIENT = 'Jellyfin Web';

/**
 * Signs `device` in with Quick Connect, the code approved by `approver`, as the MMC does (JellyfinSignInRunner):
 * initiate, approve, then sign in with the secret, as jellyfin-web's client. Returns the credentials Jellyfin gave.
 */
export async function quickConnect({ device, deviceId, approver }) {
  const header = authorization({ client: MMC_CLIENT, device, deviceId });
  const start = await send('POST', 'QuickConnect/Initiate', { header });
  await approver.approve(start.Code);
  const answer = await send('POST', 'Users/AuthenticateWithQuickConnect', { body: { Secret: start.Secret }, header });
  return { serverId: answer.ServerId, userId: answer.User.Id, accessToken: answer.AccessToken };
}

/** The Jellyfin surface's script `name` (Sources/MMCHome/Resources/jellyfin). */
export const surfaceScript = (name) =>
  readFileSync(new URL(`../../../Sources/MMCHome/Resources/jellyfin/${name}`, import.meta.url), 'utf8');

/**
 * Opens jellyfin-web in `page` signed in as the MMC signs it in: setup.js with `deviceId` before every load, Quick
 * Connect approved by `approver`, then sign-in.js with the entry JellyfinWeb.credentialsEntry builds, and a reload.
 */
export async function openSignedIn(page, { deviceId, approver }) {
  await page.addInitScript({ content: surfaceScript('setup.js').replace('/* MMC_DEVICE_ID */ null', `"${deviceId}"`) });
  await page.goto(`${SERVER_URL}/web/`);
  const credentials = await quickConnect({ device: 'MMC tests', deviceId, approver });
  const entry = {
    Id: credentials.serverId,
    ManualAddress: SERVER_URL.replace(/\/+$/, ''),
    manualAddressOnly: true,
    LastConnectionMode: 2,
    AccessToken: credentials.accessToken,
    UserId: credentials.userId,
  };
  const written = await page.evaluate(([source, value]) => (0, eval)(`(${source})`)(value), [
    surfaceScript('sign-in.js'),
    entry,
  ]);
  if (written !== true) throw new Error('jellyfin-web took no sign-in');
  await page.goto(`${SERVER_URL}/web/`);
}

/** Whether two Jellyfin ids are one, as `JellyfinV1.sameID` compares them: in either case, with or without dashes. */
export const sameId = (a, b) => {
  const plain = (id) => String(id).toLowerCase().replaceAll('-', '');
  return plain(a) === plain(b);
};
