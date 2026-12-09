// The looks of the home screen that the layout checks and the screenshots cover, at the screens they cover.
import { expect, GRACE_MS } from './fixtures.mjs';

export const SCREENS = [
  { name: '1080p', width: 1920, height: 1080 },
  { name: '2160p', width: 3840, height: 2160 },
];

/** Sets up each look of the home screen. */
export const LOOKS = {
  'not paired': async () => {},
  'not paired, on an app': async (home) => {
    await home.press('ArrowDown', 'ArrowRight');
  },
  connected: async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    sim.send({ command: 'state', power: 'on', nowPlaying: { title: 'Big Buck Bunny', state: 'playing' } });
    await expect(home.nowPlaying).toHaveText('Big Buck Bunny');
    await home.press('ArrowRight', 'ArrowRight', 'ArrowRight', 'ArrowRight');
  },
  unreachable: async (home) => {
    await home.pauseClock();
    await home.change({ command: 'home', paired: true });
    await home.run(GRACE_MS);
    await expect(home.notice).toBeVisible();
  },
  'pairing help': async (home) => {
    await home.press('Enter');
    await expect(home.panel).toBeVisible();
  },
  settings: async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    await home.expectLink('connected');
    await home.openSettings();
    await home.press('ArrowDown', 'ArrowDown', 'ArrowRight');
  },
  'settings in German': async (home, sim) => {
    sim.send({ command: 'home', language: 'de' });
    await expect(home.nowPlaying).toHaveText('Es läuft nichts');
    await home.openSettings();
  },
  'unpair dialog': async (home, sim) => {
    sim.send({ command: 'home', paired: true, homeControl: 'connected' });
    await home.expectLink('connected');
    await home.openSettings();
    await home.press('Enter');
    await expect(home.dialog).toBeVisible();
  },
};

/** A file name for a look at a screen. */
export const shotName = (screen, look) => `${screen.name}-${look.replaceAll(/[^a-z0-9]+/g, '-')}`;
