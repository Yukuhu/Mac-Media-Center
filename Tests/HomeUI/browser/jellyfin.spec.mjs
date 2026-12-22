// Jellyfin (docs/superpowers/specs/2026-12-10-jellyfin-design.md): the panel while Home Control has named no server,
// the tile and `mmc:jellyfin` opening jellyfin-web once it has, and a Home Control without `jellyfin.v1` not heard.
import { expect, test } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';

/** The values of docs/protocol/v1/fixtures/jellyfin.json. */
const SERVER = {
  type: 'jellyfin',
  serverUrl: 'http://jf.local:8096',
  serverId: '4c2a9e1f7b3d4a6e8c0f2b4d6a8e0c2f',
  userId: 'b7e3f1a9c5d24e6f8a0b2c4d6e8f0a1b',
};
const JELLYFIN = ['control.v1', 'jellyfin.v1'];

/** Moves to the Jellyfin tile, the first of the Apps row. */
async function focusJellyfinTile(home) {
  await home.press('Home');
  if ((await home.focused.getAttribute('data-item')) === 'pair') await home.press('ArrowDown');
  for (let i = 0; i < 10 && (await home.focused.getAttribute('data-item')) !== 'app:jellyfin'; i += 1) {
    await home.press('ArrowLeft');
  }
  await home.expectFocus('app:jellyfin');
}

const inFront = (surface) => (event) => event.event === 'front' && event.surface === surface;

test('without a server, the Jellyfin tile says where to set Jellyfin up', async ({ home, sim }) => {
  await focusJellyfinTile(home);
  await expect(home.heroLine).toHaveText('Jellyfin isn’t set up yet. Press OK to see how.');
  await home.press('Enter');
  await expect(home.panel).toBeVisible();
  await expect(home.panelTitle).toHaveText('Jellyfin isn’t set up');
  await expect(home.panelBody).toContainText('In Home Control, turn on Jellyfin and add this Mac.');
  await expect(home.page.locator('#panel-back')).toHaveText('Back');

  await home.press('Escape');
  await expect(home.panel).toBeHidden();
  await home.expectFocus('app:jellyfin');
  expect(sim.opened()).toEqual([]);
  expect(sim.events.some(inFront('jellyfin'))).toBe(false);
});

test('once Home Control names its server, the tile opens Jellyfin', async ({ home, sim }) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  // The MMC lists every feature it has; both sides use those both list.
  expect((await control.next('welcome')).features).toEqual(['control.v1', 'jellyfin.v1', 'feed.v1', 'requests.v1']);
  control.send(SERVER);
  const named = await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  // Without its path; the page never hears the address at all.
  expect(named.server).toBe('http://jf.local:8096');

  await focusJellyfinTile(home);
  await expect(home.heroLine).toHaveText('Opens Jellyfin');
  await home.press('Enter');
  expect((await sim.event((event) => event.app === 'jellyfin', 'open line')).uri).toBe('mmc:jellyfin');
  await sim.event(inFront('jellyfin'), 'Jellyfin in front');
  await expect(home.panel).toBeHidden();
  await control.until(
    () => control.messages.some((message) => message.type === 'state' && message.currentApp === 'jellyfin'),
    'currentApp jellyfin',
  );
  expect(await home.page.content()).not.toContain('jf.local');
  control.drop();
});

test('mmc:jellyfin from Home Control opens Jellyfin', async ({ sim }) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send({ ...SERVER, serverUrl: 'http://192.168.1.5:8096/' });
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  await sim.event(inFront('jellyfin'), 'Jellyfin in front');
  // A link on the server opens there too; HOME brings the home screen back.
  sim.key('HOME');
  await sim.event(inFront('home'), 'home line');
  control.send({ type: 'openLink', uri: 'http://192.168.1.5:8096/web/#/details?id=1' });
  await expect.poll(() => sim.events.filter(inFront('jellyfin')).length).toBe(2);
  control.drop();
});

test('a Home Control that does not list jellyfin.v1 is not heard', async ({ home, sim }) => {
  const control = await pairAndConnect(sim);
  control.send(SERVER);
  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  // A key after them: once mmc-sim prints it, it has handled what came before.
  control.send({ type: 'key', key: 'DPAD_LEFT', press: 'short' });
  await sim.event((event) => event.event === 'key' && event.key === 'DPAD_LEFT', 'key line');

  expect(sim.events.some((event) => event.event === 'jellyfin')).toBe(false);
  expect(sim.events.some(inFront('jellyfin'))).toBe(false);
  await focusJellyfinTile(home);
  await home.press('Enter');
  await expect(home.panelTitle).toHaveText('Jellyfin isn’t set up');
  control.drop();
});

// Signing in through Home Control (docs/superpowers/specs/2026-12-10-jellyfin-sign-in-design.md). Here nothing listens
// at the server's address, so the sign-in fails; the whole sign-in runs against a real server in jellyfin-server/.
test('a sign-in that cannot reach the server says so on the TV; OK tries again, Back closes', async ({ overlay, sim }) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send({ ...SERVER, serverUrl: 'http://127.0.0.1:9' });
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  const card = overlay.page.locator('#signin');
  await expect(card).toBeHidden();

  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  const failed = (event) => event.event === 'jellyfinSignIn' && event.step === 'failed';
  expect((await sim.event(failed, 'failed sign-in line')).reason).toBe('unreachable');
  await expect(card).toBeVisible();
  await expect(overlay.page.locator('#signin-title')).toHaveText('Jellyfin sign-in failed');
  await expect(card).toContainText('The Jellyfin server didn’t answer.');
  await expect(overlay.page.locator('#signin-code')).toBeHidden();
  await expect(overlay.page.locator('#signin-button')).toHaveText('Try again');

  // Home Control's remote reaches the card: OK tries again, Back closes it.
  sim.key('DPAD_CENTER');
  await expect.poll(() => sim.events.filter(failed).length).toBe(2);
  sim.key('BACK');
  await sim.event((event) => event.event === 'jellyfinSignIn' && event.step === 'closed', 'closed line');
  await expect(card).toBeHidden();
  control.drop();
});

// Home Control plays to the Mac (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md): playback starting in
// a hidden Jellyfin brings it to the front, waking the screen first; another surface's playback brings nothing.
test('playback starting in a hidden Jellyfin brings it to the front, waking the screen', async ({ sim }) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send(SERVER);
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');

  sim.key('POWER');
  await sim.event((event) => event.event === 'display' && event.action === 'sleep', 'display sleep line');
  // YouTube's comes first, in order: once Jellyfin is in front, it has been heard, and brought nothing.
  sim.send({ command: 'surfacePlaying', surface: 'youtube' });
  sim.send({ command: 'surfacePlaying', surface: 'jellyfin' });
  await sim.event(inFront('jellyfin'), 'Jellyfin in front');
  const wake = sim.events.findIndex((event) => event.event === 'display' && event.action === 'wake');
  expect(wake).toBeGreaterThan(-1);
  expect(wake).toBeLessThan(sim.events.findIndex(inFront('jellyfin')));
  expect(sim.events.filter((event) => event.event === 'front')).toEqual([{ event: 'front', surface: 'jellyfin' }]);
  await control.until(
    () => control.messages.some((message) => message.type === 'state' && message.currentApp === 'jellyfin'),
    'currentApp jellyfin',
  );
  control.drop();
});

// docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J19.
test('playback starting in the Jellyfin in front wakes the screen, and the screen turning off pauses it', async ({ sim }) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send(SERVER);
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  control.send({ type: 'openLink', uri: 'mmc:jellyfin' });
  await sim.event(inFront('jellyfin'), 'Jellyfin in front');

  sim.key('POWER');
  await sim.event((event) => event.event === 'display' && event.action === 'sleep', 'display sleep line');
  expect(sim.events.filter((event) => event.event === 'pause')).toEqual([{ event: 'pause', surface: 'jellyfin' }]);
  sim.send({ command: 'surfacePlaying', surface: 'jellyfin' });
  await sim.event((event) => event.event === 'display' && event.action === 'wake', 'display wake line');
  // A key after it: once mmc-sim prints what it does, what playback brought has been printed too.
  sim.key('VOLUME_UP');
  await sim.event((event) => event.event === 'volume', 'volume line');
  expect(sim.events.filter((event) => event.event === 'front')).toEqual([{ event: 'front', surface: 'jellyfin' }]);
  control.drop();
});

// docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J20.
test('the tile loads a Jellyfin page without a session afresh, and shows one that has it as it was left', async ({
  home,
  sim,
}) => {
  const control = await pairAndConnect(sim, JELLYFIN);
  control.send(SERVER);
  await sim.event((event) => event.event === 'jellyfin', 'jellyfin line');
  const opened = () => sim.events.filter(inFront('jellyfin')).length;
  const reloads = () => sim.events.filter((event) => event.event === 'reload');
  await focusJellyfinTile(home);
  await home.press('Enter');
  await expect.poll(opened).toBe(1);
  expect(reloads()).toEqual([]);

  // The server restarted while the page was hidden, and jellyfin-web lost its session.
  sim.key('HOME');
  await sim.event(inFront('home'), 'home line');
  sim.send({ command: 'jellyfinPage', usable: false });
  await focusJellyfinTile(home);
  await home.press('Enter');
  await expect.poll(opened).toBe(2);
  expect(reloads()).toEqual([{ event: 'reload', surface: 'jellyfin' }]);
  const reload = sim.events.findIndex((event) => event.event === 'reload');
  expect(reload).toBeLessThan(sim.events.findLastIndex(inFront('jellyfin')));

  // Loaded afresh, it has a session again.
  sim.key('HOME');
  await expect.poll(() => sim.events.filter(inFront('home')).length).toBe(2);
  await focusJellyfinTile(home);
  await home.press('Enter');
  await expect.poll(opened).toBe(3);
  expect(reloads()).toHaveLength(1);
  control.drop();
});
