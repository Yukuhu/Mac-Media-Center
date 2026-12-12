// Home Control plays to the Mac's jellyfin-web (docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md):
// jellyfin-web, signed in as the MMC signs it in, takes Home Control's PlayNow through the server and plays the clip
// from where Home Control says, and the surface's playback script hears it. Chromium only: the WebKit here blocks
// autoplay, which the Mac's surfaces allow (`mediaTypesRequiringUserActionForPlayback = []`); its session is checked
// in sign-in.spec.mjs.
import { expect, test } from '@playwright/test';
import {
  JellyfinApp,
  TEST_ITEM,
  leaveJellyfin,
  newDeviceId,
  openSignedIn,
  surfaceScript,
  watchSession,
} from './jellyfin.mjs';

test.skip(({ browserName }) => browserName !== 'chromium', 'WebKit here blocks autoplay');
test.use({ launchOptions: { args: ['--autoplay-policy=no-user-gesture-required'] } });

test.afterEach(leaveJellyfin);

test('Home Control’s PlayNow plays in jellyfin-web from where it says, the script hears it, Pause pauses', async ({
  page,
}) => {
  const deviceId = newDeviceId();
  const homeControl = await JellyfinApp.signIn();
  // The Mac's handler, which keeps what the script posts. The Mac runs the script in a world of its own; here, in the
  // page's, after the handler.
  await page.addInitScript(() => {
    window.posted = [];
    window.webkit = { messageHandlers: { mmcPlayback: { postMessage: (message) => window.posted.push(message) } } };
  });
  await page.addInitScript({ content: surfaceScript('playback.js') });
  const watch = watchSession(page);
  await openSignedIn(page, { deviceId, approver: homeControl });
  await expect(page).toHaveURL(/#\/home/, { timeout: 15_000 });

  // A wait on what the server says ends, when it fails, with what the page and the server told each other.
  const explained = (waiting) => waiting.catch(async (error) => {
    throw await watch.explained(error);
  });
  const sessions = await watch.controllable(homeControl, deviceId);
  expect(sessions).toEqual([expect.objectContaining({ supportsRemoteControl: true })]);
  const [session] = sessions;
  expect(await page.evaluate(() => window.posted)).toEqual([]);

  await homeControl.play(session.id, TEST_ITEM, { startSeconds: 5 });
  await expect(page).toHaveURL(/#\/video/, { timeout: 15_000 });
  await expect
    .poll(() => page.evaluate(() => {
      const video = document.querySelector('video');
      return video !== null && !video.paused && video.currentTime >= 5;
    }), { timeout: 15_000 })
    .toBe(true);
  await explained(expect.poll(() => homeControl.playing(session.id)).toEqual({ item: TEST_ITEM, paused: false }));
  const posted = await page.evaluate(() => window.posted);
  expect(posted.length).toBeGreaterThan(0);
  expect(new Set(posted)).toEqual(new Set(['playing']));

  // A `playing` event the page makes up is not playback.
  const madeUp = await page.evaluate(() => {
    const before = window.posted.length;
    document.querySelector('video').dispatchEvent(new Event('playing'));
    return window.posted.length - before;
  });
  expect(madeUp).toBe(0);

  // jellyfin-web drops a report made while another is on its way (`noProgressReportOnItsWay`): a Pause it took then
  // would never reach the server.
  await watch.noProgressReportOnItsWay();
  await homeControl.pause(session.id);
  await expect.poll(() => page.evaluate(() => document.querySelector('video').paused)).toBe(true);
  await explained(expect.poll(() => homeControl.playing(session.id)).toEqual({ item: TEST_ITEM, paused: true }));
});
