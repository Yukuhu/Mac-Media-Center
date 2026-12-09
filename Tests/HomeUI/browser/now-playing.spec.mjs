// Now playing (docs/superpowers/specs/2026-12-09-now-playing-design.md): what the surface in front shows, as the Mac
// app reads it, reaches Home Control and the home screen's top bar.
import { expect, test } from './fixtures.mjs';
import { pairAndConnect } from './home-control.mjs';

/** The `nowPlaying` of the last state Home Control was sent. */
function lastNowPlaying(homeControl) {
  return homeControl.messages.filter((message) => message.type === 'state').at(-1)?.nowPlaying ?? null;
}

test('Home Control hears what a service plays, and the home screen shows it paused once left', async ({ home, sim }) => {
  const homeControl = await pairAndConnect(sim);
  homeControl.send({ type: 'openLink', uri: 'https://www.youtube.com/watch?v=aqz-KE-bpKQ' });
  await sim.event((event) => event.event === 'front' && event.surface === 'youtube', 'front line');
  // The page's title, without YouTube's name, and WebKit's playback state.
  sim.send({ command: 'surface', title: 'Big Buck Bunny - YouTube', playback: 'playing' });
  await expect.poll(() => lastNowPlaying(homeControl)).toEqual({ title: 'Big Buck Bunny', state: 'playing' });
  sim.send({ command: 'surface', title: 'Big Buck Bunny - YouTube', playback: 'paused' });
  await expect.poll(() => lastNowPlaying(homeControl)).toEqual({ title: 'Big Buck Bunny', state: 'paused' });
  sim.send({ command: 'surface', title: 'Big Buck Bunny - YouTube', playback: 'playing' });
  await expect.poll(() => lastNowPlaying(homeControl)).toEqual({ title: 'Big Buck Bunny', state: 'playing' });
  // Home: the Mac app pauses the surface it leaves.
  homeControl.send({ type: 'key', key: 'HOME', press: 'short' });
  await sim.event((event) => event.event === 'front' && event.surface === 'home', 'home line');
  await expect.poll(() => lastNowPlaying(homeControl)).toEqual({ title: 'Big Buck Bunny', state: 'paused' });
  await expect(home.nowPlaying).toContainText('Big Buck Bunny');
});
