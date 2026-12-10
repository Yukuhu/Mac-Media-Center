// The real Jellyfin server these tests run against (scripts/ci/jellyfin-test-server.sh), named in JELLYFIN_TEST_URL,
// JELLYFIN_TEST_USER and JELLYFIN_TEST_PASSWORD, and what Home Control and other Jellyfin apps do on it: sign in as
// the user, approve a Quick Connect code, list the devices signed in.
import crypto from 'node:crypto';

const URL_ = process.env.JELLYFIN_TEST_URL;
const USER = process.env.JELLYFIN_TEST_USER;
const PASSWORD = process.env.JELLYFIN_TEST_PASSWORD;
if (!URL_ || !USER || !PASSWORD) {
  throw new Error('These tests need a Jellyfin test server: JELLYFIN_TEST_URL, JELLYFIN_TEST_USER, JELLYFIN_TEST_PASSWORD');
}

/** The server's base URL, as Home Control names it. */
export const SERVER_URL = URL_;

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

  /** Every session of the device `deviceId`, controllable or not: `{id, client}` each. */
  async sessions(deviceId) {
    const answer = await send('GET', 'Sessions', { header: this.header });
    return answer
      .filter((session) => session.DeviceId === deviceId)
      .map((session) => ({ id: session.Id, client: session.Client }));
  }

  /** Makes another user, as the administrator does; returns its name and password. */
  async newUser() {
    const name = `guest-${crypto.randomBytes(4).toString('hex')}`;
    const password = crypto.randomBytes(12).toString('hex');
    await send('POST', 'Users/New', { body: { Name: name, Password: password }, header: this.header });
    return { name, password };
  }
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

/** Whether two Jellyfin ids are one, as `JellyfinV1.sameID` compares them: in either case, with or without dashes. */
export const sameId = (a, b) => {
  const plain = (id) => String(id).toLowerCase().replaceAll('-', '');
  return plain(a) === plain(b);
};
