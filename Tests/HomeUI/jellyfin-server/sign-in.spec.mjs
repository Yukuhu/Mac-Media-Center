// Signing in to Jellyfin through Home Control, against a real Jellyfin server
// (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md). mmc-sim runs the sign-in as the Mac app does and shows
// the card in its overlay page; a Home Control stand-in, signed in to Jellyfin as the household's user, approves the
// code it is sent. The last tests sign jellyfin-web itself in with the surface's scripts, as the Mac app does.
import { readFileSync } from 'node:fs';
import { expect, test } from '../browser/fixtures.mjs';
import { pairAndConnect } from '../browser/home-control.mjs';
import {
  JellyfinApp,
  MMC_CLIENT,
  SERVER_URL,
  leaveJellyfin,
  newDeviceId,
  quickConnect,
  sameId,
  watchSession,
} from './jellyfin.mjs';

const JELLYFIN = ['control.v1', 'jellyfin.v1'];

/** Pairs a Home Control stand-in that speaks jellyfin.v1, signed in to Jellyfin as `app`, and names the server. */
async function homeControlNamingServer(sim, app) {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send({ type: 'jellyfin', serverUrl: SERVER_URL, serverId: app.serverId, userId: app.userId });
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  return control;
}

const signInStep = (step) => (event) => event.event === 'jellyfinSignIn' && event.step === step;
const signedIn = (event) => event.event === 'jellyfinSignedIn';

test.afterEach(leaveJellyfin);

test('Home Control approves the code on the TV, and the MMC signs in to Jellyfin as its user', async ({
  overlay,
  sim,
}) => {
  const homeControl = await JellyfinApp.signIn();
  const control = await homeControlNamingServer(sim, homeControl);
  const card = overlay.page.locator('#signin');

  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  const asked = await control.next('jellyfinQuickConnect');
  expect(asked.code).toMatch(/^[0-9]{6}$/);
  // The TV shows the code Home Control approves; mmc-sim's line leaves it out.
  await expect(card).toBeVisible();
  await expect(overlay.page.locator('#signin-title')).toHaveText('Signing in to Jellyfin');
  await expect(card).toContainText('Home Control is approving the code.');
  await expect(overlay.page.locator('#signin-code-digits')).toHaveText(asked.code);
  const waiting = await sim.event(signInStep('waiting'), 'waiting line');
  expect(JSON.stringify(waiting)).not.toContain(asked.code);

  await homeControl.approve(asked.code);
  control.send({ type: 'jellyfinQuickConnectResult', id: asked.id, ok: true });

  const done = await sim.event(signedIn, 'jellyfinSignedIn line');
  expect(sameId(done.userId, homeControl.userId)).toBe(true);
  expect(sameId(done.serverId, homeControl.serverId)).toBe(true);
  expect(done.deviceId).toMatch(/^[0-9a-f]{32}$/);
  // Home Control hears which device signed in, for its own list of Jellyfin's clients.
  const client = await control.next('jellyfinClient');
  expect(client.deviceId).toBe(done.deviceId);
  expect(sameId(client.userId, homeControl.userId)).toBe(true);
  await sim.event(signInStep('closed'), 'closed line');
  await expect(card).toBeHidden();

  // Jellyfin lists the MMC among the user's devices, as jellyfin-web's client, whose token it is.
  const device = (await homeControl.devices()).find((each) => each.id === done.deviceId);
  expect(device?.appName).toBe(MMC_CLIENT);
  expect(sameId(device?.userId, homeControl.userId)).toBe(true);

  // Signed in, the MMC keeps Jellyfin alive for Home Control to play to, and its playback brings it to the front
  // (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md).
  const kept = await sim.event((event) => event.event === 'keepAlive', 'keepAlive line');
  expect(kept).toEqual({ event: 'keepAlive', surface: 'jellyfin', server: SERVER_URL });
  sim.key('HOME');
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
  sim.send({ command: 'surfacePlaying', surface: 'jellyfin' });
  await expect
    .poll(() => sim.events.filter((event) => event.event === 'front' && event.surface === 'jellyfin').length)
    .toBe(2);
  control.drop();
});

test('when Home Control cannot approve, the code is approved in another Jellyfin app', async ({ overlay, sim }) => {
  const homeControl = await JellyfinApp.signIn();
  const control = await homeControlNamingServer(sim, homeControl);

  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  const asked = await control.next('jellyfinQuickConnect');
  control.send({
    type: 'jellyfinQuickConnectResult',
    id: asked.id,
    ok: false,
    reasonCode: 'approvalUnsupported',
    reason: 'Jellyfin refused Home Control’s credential for approving codes.',
  });
  expect((await sim.event(signInStep('approveElsewhere'), 'approveElsewhere line')).reason).toBe('approvalUnsupported');
  await expect(overlay.page.locator('#signin-title')).toHaveText('Approve the code');
  await expect(overlay.page.locator('#signin')).toContainText('Jellyfin doesn’t let Home Control’s sign-in approve codes.');
  await expect(overlay.page.locator('#signin')).toContainText('under Quick Connect');

  // Someone reads the code off the TV and approves it in a Jellyfin app on their phone.
  const shown = await overlay.page.locator('#signin-code-digits').textContent();
  expect(shown).toBe(asked.code);
  const phone = await JellyfinApp.signIn({ device: 'Phone' });
  await phone.approve(shown);

  const done = await sim.event(signedIn, 'jellyfinSignedIn line');
  expect(sameId(done.userId, homeControl.userId)).toBe(true);
  await control.next('jellyfinClient');
  await expect(overlay.page.locator('#signin')).toBeHidden();
  control.drop();
});

test('a code another user approves signs no one in', async ({ overlay, sim }) => {
  const homeControl = await JellyfinApp.signIn();
  const guest = await JellyfinApp.signIn({ ...(await homeControl.newUser()), device: 'Guest’s phone' });
  const control = await homeControlNamingServer(sim, homeControl);

  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  const asked = await control.next('jellyfinQuickConnect');
  // Approved by a guest, while Home Control says it approved: Jellyfin signs in the guest, and the MMC refuses that.
  await guest.approve(asked.code);
  control.send({ type: 'jellyfinQuickConnectResult', id: asked.id, ok: true });

  expect((await sim.event(signInStep('failed'), 'failed line')).reason).toBe('otherUser');
  await expect(overlay.page.locator('#signin-title')).toHaveText('Jellyfin sign-in failed');
  await expect(overlay.page.locator('#signin')).toContainText('Jellyfin signed in another user than Home Control’s.');
  expect(sim.events.some(signedIn)).toBe(false);
  expect(control.messages.some((message) => message.type === 'jellyfinClient')).toBe(false);
  control.drop();
});

// jellyfin-web, served by the server, with the scripts the Mac app's Jellyfin surface runs
// (Sources/MMCHome/Resources/jellyfin): setup.js before every load, then sign-in.js with the credentials and a reload.
const resource = (name) =>
  readFileSync(new URL(`../../../Sources/MMCHome/Resources/jellyfin/${name}`, import.meta.url), 'utf8');

test('jellyfin-web, given the credentials, opens signed in as the MMC, laid out for a TV', async ({ page }) => {
  const deviceId = newDeviceId();
  const homeControl = await JellyfinApp.signIn();
  // The id written as JellyfinWeb.setupScript(deviceId:) writes it.
  await page.addInitScript({ content: resource('setup.js').replace('/* MMC_DEVICE_ID */ null', `"${deviceId}"`) });
  const watch = watchSession(page);
  await page.goto(`${SERVER_URL}/web/`);
  // Not signed in: jellyfin-web asks who is signing in.
  await expect(page).toHaveURL(/#\/(login|selectserver)/, { timeout: 15_000 });
  const call = (name, ...args) =>
    page.evaluate(([source, values]) => (0, eval)(`(${source})`)(...values), [resource(name), args]);
  expect(await call('signed-in.js', homeControl.serverId, homeControl.userId)).toBe(false);

  const credentials = await quickConnect({ device: 'MMC tests', deviceId, approver: homeControl });
  // The entry as JellyfinWeb.credentialsEntry(server:credentials:) builds it.
  const entry = {
    Id: credentials.serverId,
    ManualAddress: SERVER_URL.replace(/\/+$/, ''),
    manualAddressOnly: true,
    LastConnectionMode: 2,
    AccessToken: credentials.accessToken,
    UserId: credentials.userId,
  };
  expect(await call('sign-in.js', entry)).toBe(true);
  // The page signed in keeps the sign-in, in the engine itself: what its jellyfin-web, started before, writes back over
  // it or removes is dropped (J17), as only Storage.prototype's own methods can catch it. Anything else is stored.
  const kept = await page.evaluate(() => {
    localStorage.setItem('jellyfin_credentials', JSON.stringify({ Servers: [] }));
    localStorage.removeItem('jellyfin_credentials');
    localStorage.setItem('mmc-probe', '1');
    const probe = localStorage.getItem('mmc-probe');
    localStorage.removeItem('mmc-probe');
    return probe;
  });
  expect(kept).toBe('1');
  expect(await call('signed-in.js', homeControl.serverId, homeControl.userId)).toBe(true);
  await page.goto(`${SERVER_URL}/web/`);

  await expect(page).toHaveURL(/#\/home/, { timeout: 15_000 });
  await expect(page.locator('html')).toHaveClass(/layout-tv/);
  expect(await call('signed-in.js', homeControl.serverId, homeControl.userId)).toBe(true);
  expect(await page.evaluate(() => window.localStorage.getItem('_deviceId2'))).toBe(deviceId);

  // One session for the device, jellyfin-web's, which Home Control's user can control: Home Control plays to it
  // (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md). jellyfin-web reports its capabilities once it has
  // checked its sign-in with the server, a moment after it shows Home.
  const controllable = [expect.objectContaining({ client: 'Jellyfin Web', supportsRemoteControl: true })];
  expect(await watch.controllable(homeControl, deviceId)).toEqual(controllable);

  // Still signed in after another load, as after the Mac app starts again. The load waited for that check above:
  // jellyfin-web drops its token when the check fails, and a load that cuts it short fails it. A reload keeps the
  // address's #/home, so the address alone does not show that jellyfin-web kept its sign-in; its check does.
  const checked = page.waitForResponse((response) => new URL(response.url()).pathname === '/System/Info', {
    timeout: 15_000,
  });
  await page.reload();
  expect((await checked).status()).toBe(200);
  await expect(page).toHaveURL(/#\/home/, { timeout: 15_000 });
  expect(await call('signed-in.js', homeControl.serverId, homeControl.userId)).toBe(true);
  const device = (await homeControl.devices()).find((each) => each.id === deviceId);
  expect(sameId(device?.userId, homeControl.userId)).toBe(true);
  expect(await watch.controllable(homeControl, deviceId)).toEqual(controllable);
  expect(await homeControl.sessions(deviceId)).toHaveLength(1);
});
