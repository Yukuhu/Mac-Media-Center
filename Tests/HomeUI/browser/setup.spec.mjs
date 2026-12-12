// The first-run setup (docs/superpowers/specs/2026-12-10-first-run-setup-design.md), on the home page with mmc-sim:
// its steps from Welcome to Finish, the remote test driven by mmc-sim's local keys, Back, Home, the language, pairing
// during the setup, and Settings' "Run setup again".
import { PROMPT_ARM_MS, expect, test } from './fixtures.mjs';
import { HELLO_PAIRING, connectHomeControl } from './home-control.mjs';

/** The required buttons, as Home Control names their keys. */
const REQUIRED = ['DPAD_UP', 'DPAD_DOWN', 'DPAD_LEFT', 'DPAD_RIGHT', 'DPAD_CENTER', 'BACK', 'HOME'];

/** The setup as a test reads it. */
function setupOf(home) {
  const root = home.page.locator('#setup');
  return {
    root,
    title: home.page.locator('#setup-title'),
    progress: home.page.locator('#setup-progress'),
    body: home.page.locator('#setup-body'),
    focused: root.locator('.is-focused'),
    key: (button) => root.locator(`.setup-key[data-button="${button}"]`),
    check: (id) => root.locator(`.setup-check[data-check="${id}"]`),
    choice: (item) => root.locator(`.choice[data-item="${item}"]`),
  };
}

async function expectStep(home, step) {
  await expect(home.page.locator('#setup')).toHaveAttribute('data-step', step);
}

async function expectSetupFocus(home, item) {
  const { focused } = setupOf(home);
  await expect(focused).toHaveCount(1);
  await expect(focused).toHaveAttribute('data-item', item);
}

/** Presses a key of the local remote through mmc-sim, as a keyboard-class remote would. */
function localKey(sim, key) {
  sim.send({ command: 'localKey', key });
}

/** From the welcome step, on through the remote test to the network step. */
async function passTheRemoteTest(home, sim) {
  await home.press('ArrowDown', 'Enter');
  await expectStep(home, 'remote');
  for (const key of REQUIRED) localKey(sim, key);
  await expect(setupOf(home).body).toContainText('Every button works. Press OK to go on.');
  localKey(sim, 'DPAD_CENTER');
  await expectStep(home, 'network');
}

test.describe('on a first start', () => {
  test.use({ simArgs: ['--setup'] });

  test('the setup walks from Welcome to Finish, and the home screen follows', async ({ home, sim }) => {
    const setup = setupOf(home);
    await expect(setup.root).toBeVisible();
    await expect(setup.title).toHaveText('Welcome to Mac Media Center');
    await expect(setup.progress).toHaveText('Setup · step 1 of 8');
    await expectSetupFocus(home, 'language:en');
    await expect(setup.choice('language:en')).toHaveClass(/is-selected/);

    await passTheRemoteTest(home, sim);
    await sim.event((event) => event.event === 'setup' && event.step === 'network', 'the network step');
    await expect(setup.body).toContainText('This Mac’s address: 127.0.0.1');
    // mmc-sim cannot check the Mac's firewall.
    await expect(setup.check('firewall')).toHaveAttribute('data-verdict', 'unknown');
    await expect(setup.check('firewall')).toContainText('Could not be checked');
    await expectSetupFocus(home, 'next');

    await home.press('Enter');
    await expectStep(home, 'power');
    await expect(setup.root.locator('.setup-check')).toHaveCount(5);
    await expect(setup.check('screenLock')).toContainText('Not checked.');

    await home.press('Enter');
    await expectStep(home, 'startAtLogin');
    await expect(setup.choice('startAtLogin:on')).toHaveClass(/is-selected/);
    await home.press('ArrowUp');
    await expectSetupFocus(home, 'startAtLogin:on');
    await home.press('ArrowRight', 'Enter');
    await expect(setup.choice('startAtLogin:off')).toHaveClass(/is-selected/);
    await home.press('ArrowDown');
    await expectSetupFocus(home, 'next');

    await home.press('Enter');
    await expectStep(home, 'display');
    await expect(setup.root.locator('.setup-check')).toHaveCount(4);
    await home.press('Enter');
    await expectStep(home, 'homeControl');
    await expect(setup.body).toContainText('add this Mac by its address: 127.0.0.1');
    await expect(setup.body).toContainText('You can also pair later, from Settings.');
    await home.press('Enter');
    await expectStep(home, 'done');
    await expectSetupFocus(home, 'finish');
    await expect(setup.body).toContainText('Unplug the keyboard and mouse.');

    await home.press('Enter');
    const finished = await sim.event((event) => event.event === 'setupFinished', 'setupFinished line');
    expect(finished.startAtLogin).toBe(false);
    await expect(setup.root).toBeHidden();
    await expect(home.tiles.first()).toBeVisible();
    await expect(home.focused).toHaveCount(1);
    expect(sim.events.filter((event) => event.event === 'setup').map((event) => event.step)).toEqual([
      'remote',
      'network',
      'power',
      'startAtLogin',
      'display',
      'homeControl',
      'done',
    ]);
  });

  test('the remote test needs every required button from a local remote, and OK after them', async ({ home, sim }) => {
    const setup = setupOf(home);
    await home.press('ArrowDown', 'Enter');
    await expectStep(home, 'remote');
    // Home Control's keys do nothing, and neither do the page's own: the host keeps the remote's keys meanwhile.
    sim.key('DPAD_UP');
    await home.press('Enter', 'Escape');
    localKey(sim, 'DPAD_CENTER');
    await expect(setup.key('ok')).toHaveClass(/is-lit/);
    await expect(setup.key('up')).not.toHaveClass(/is-lit/);
    await expectStep(home, 'remote');

    sim.send({ command: 'controller', button: 'home', pressed: true });
    sim.send({ command: 'controller', button: 'home', pressed: false });
    sim.send({ command: 'media', action: 'togglePlayPause' });
    await expect(setup.key('home')).toHaveClass(/is-lit/);
    await expect(setup.key('playPause')).toHaveClass(/is-lit/);
    await expect(setup.body).toContainText('Hold the controller’s Home button to bring the screen back from Steam.');
    for (const key of ['DPAD_UP', 'DPAD_DOWN', 'DPAD_LEFT', 'DPAD_RIGHT']) localKey(sim, key);
    await expect(setup.key('right')).toHaveClass(/is-lit/);
    await expect(setup.body).not.toContainText('Every button works.');
    // Back lights its button: it does not go back.
    localKey(sim, 'BACK');
    await expect(setup.body).toContainText('Every button works. Press OK to go on.');
    await expectStep(home, 'remote');
    localKey(sim, 'DPAD_CENTER');
    await expectStep(home, 'network');
  });

  test('Back goes to the step before, and Home does not leave the setup', async ({ home, sim }) => {
    await passTheRemoteTest(home, sim);
    await home.press('Enter');
    await expectStep(home, 'power');
    await home.press('Home');
    await expectStep(home, 'power');
    await home.press('Escape');
    await expectStep(home, 'network');
    await home.press('Escape');
    await expectStep(home, 'remote');
    // The test stays complete: OK goes on again.
    localKey(sim, 'DPAD_CENTER');
    await expectStep(home, 'network');
  });
});

test.describe('in German', () => {
  test.use({ simArgs: ['--setup', '--language', 'de'] });

  test('the setup speaks German, and the language can be changed on its first step', async ({ home }) => {
    const setup = setupOf(home);
    await expect(setup.title).toHaveText('Willkommen bei Mac Media Center');
    await expect(setup.progress).toHaveText('Einrichtung · Schritt 1 von 8');
    await expectSetupFocus(home, 'language:de');
    await home.press('ArrowLeft', 'Enter');
    await expect(setup.title).toHaveText('Welcome to Mac Media Center');
    await expect(setup.choice('language:en')).toHaveClass(/is-selected/);
  });
});

test.describe('with pairing on the TV', () => {
  // mmc-sim's own arm time is off: the test moves the page's past its first second faster than mmc-sim's clock runs.
  test.use({ simArgs: ['--setup', '--pairing', 'tv', '--prompt-arm', '0'] });

  test('Home Control pairs during the setup, and the setup says so', async ({ home, sim, context }) => {
    const setup = setupOf(home);
    await passTheRemoteTest(home, sim);
    for (const step of ['power', 'startAtLogin', 'display', 'homeControl']) {
      await home.press('Enter');
      await expectStep(home, step);
    }
    await expect(setup.body).toContainText('You can also pair later, from Settings.');
    const overlay = await context.newPage();
    await overlay.goto(sim.overlayUrl);
    const homeControl = await connectHomeControl(sim);
    homeControl.send(HELLO_PAIRING);
    await expect(overlay.locator('#prompt')).toBeVisible();
    // The home page's fixture put Playwright's clock into the whole context, this page's included.
    await overlay.clock.runFor(PROMPT_ARM_MS);
    await overlay.keyboard.press('Enter');
    await homeControl.next('paired');
    await expect(setup.body).toContainText('Home Control is paired.');
    await expectStep(home, 'homeControl');
  });
});

test('Settings runs the setup again, above the home screen', async ({ home, sim }) => {
  const setup = setupOf(home);
  await home.openSettings();
  await home.press('ArrowRight');
  await home.expectSettingsFocus('run-setup');
  await expect(home.settingsFocused).toHaveText('Run setup again');
  await home.press('Enter');
  await sim.event((event) => event.event === 'setup' && event.step === 'welcome', 'the setup started');
  await expect(setup.root).toBeVisible();
  await expect(home.settings).toBeHidden();
  await expectSetupFocus(home, 'language:en');
  await home.press('Home');
  await expect(setup.root).toBeVisible();
});
