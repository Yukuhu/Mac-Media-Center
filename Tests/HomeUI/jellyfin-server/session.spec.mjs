// Whether jellyfin-web has a session on the server that Home Control can play to, as the surface's session.js asks it
// (docs/superpowers/specs/2026-12-14-jellyfin-wake-and-reload-design.md, J23): jellyfin-web signed in as the MMC signs
// it in, against a real Jellyfin server, which drops the session with the page's web socket.
import { expect, test } from '@playwright/test';
import {
  JellyfinApp,
  SERVER_URL,
  leaveJellyfin,
  newDeviceId,
  openSignedIn,
  surfaceScript,
  watchSession,
} from './jellyfin.mjs';

test.afterEach(leaveJellyfin);

/** What session.js answers in `page`, called as the Mac app calls it (`JellyfinWeb.sessionArguments`). */
const sessionWord = (page, { serverId, userId }, deviceId) =>
  page.evaluate(([source, values]) => (0, eval)(`(${source})`)(...values), [
    surfaceScript('session.js'),
    [SERVER_URL, serverId, userId, deviceId],
  ]);

test('a page without its web socket has no session, and one loaded afresh has it again', async ({ page }) => {
  const deviceId = newDeviceId();
  const homeControl = await JellyfinApp.signIn();
  // While `shut`, no web socket of the page's reaches the server, as while the server restarts.
  let shut = false;
  const open = [];
  await page.routeWebSocket(/\/socket\?/, (socket) => {
    if (shut) {
      socket.close();
      return;
    }
    open.push(socket.connectToServer(), socket);
  });
  const watch = watchSession(page);
  await openSignedIn(page, { deviceId, approver: homeControl });
  await expect(page).toHaveURL(/#\/home/, { timeout: 15_000 });
  await watch.controllable(homeControl, deviceId);
  expect(await sessionWord(page, homeControl, deviceId)).toBe('live');
  // Another device has none: the answer is this device's, not the user's.
  expect(await sessionWord(page, homeControl, newDeviceId())).toBe('none');

  shut = true;
  expect(open.length).toBeGreaterThan(0);
  await Promise.all(open.map((side) => side.close()));
  await expect.poll(() => homeControl.controllableSessions(deviceId)).toEqual([]);
  expect(await sessionWord(page, homeControl, deviceId)).toBe('none');

  shut = false;
  await page.goto(`${SERVER_URL}/web/`);
  await watch.controllable(homeControl, deviceId);
  expect(await sessionWord(page, homeControl, deviceId)).toBe('live');
});

test('a page that is not signed in says nothing of its session', async ({ page }) => {
  const homeControl = await JellyfinApp.signIn();
  await page.goto(`${SERVER_URL}/web/`);
  expect(await sessionWord(page, homeControl, newDeviceId())).toBe('unknown');
});
