// The fixtures every browser test uses: `sim`, a running mmc-sim with the home screen, and `home`, the page it serves,
// loaded, with Playwright's clock installed so that a test can move time on.
import { expect, test as base } from '@playwright/test';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import readline from 'node:readline';
import { fileURLToPath } from 'node:url';

export { expect };

const ROOT = fileURLToPath(new URL('../../../', import.meta.url));
const SIM = process.env.MMC_SIM ?? path.join(ROOT, '.build', 'debug', 'mmc-sim');
/** The longest any wait in these tests may take. */
export const WAIT_MS = 5_000;
/** The page's grace before it says Home Control is not reachable (model.js). */
export const GRACE_MS = 12_000;
/**
 * The pairing prompt's first second, in which it takes no OK (`ARM_MS` in prompt.js). A test moves the page's clock on
 * by it, faster than mmc-sim's own clock runs: give mmc-sim `--prompt-arm 0` where the page then allows.
 */
export const PROMPT_ARM_MS = 1_000;

/** One mmc-sim process: its output lines as events, and `send` for its standard input. */
class Simulator {
  constructor(child) {
    this.child = child;
    this.events = [];
    this.waiters = new Set();
    this.exited = new Promise((resolve) => child.once('exit', resolve));
    readline.createInterface({ input: child.stdout }).on('line', (line) => {
      let event;
      try {
        event = JSON.parse(line);
      } catch {
        event = { event: 'unreadable', line };
      }
      this.events.push(event);
      for (const waiter of this.waiters) waiter(event);
    });
  }

  /** Writes one command line, `{"command":…}`. */
  send(command) {
    this.child.stdin.write(`${JSON.stringify(command)}\n`);
  }

  /** The first event, printed already or yet to come, for which `match` holds; fails after WAIT_MS. */
  event(match, what) {
    const found = this.events.find(match);
    if (found) return Promise.resolve(found);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiters.delete(waiter);
        reject(new Error(`mmc-sim printed no ${what} within ${WAIT_MS} ms`));
      }, WAIT_MS);
      const waiter = (event) => {
        if (!match(event)) return;
        clearTimeout(timer);
        this.waiters.delete(waiter);
        resolve(event);
      };
      this.waiters.add(waiter);
      this.exited.then(() => {
        if (!this.waiters.has(waiter)) return;
        clearTimeout(timer);
        this.waiters.delete(waiter);
        reject(new Error(`mmc-sim ended before it printed ${what}`));
      });
    });
  }

  /** Presses a remote key through mmc-sim's input router, as Home Control's remote would. */
  key(key, press = 'short') {
    this.send({ command: 'key', key, press });
  }

  /** Every `open` event so far. */
  opened() {
    return this.events.filter((event) => event.event === 'open');
  }

  async quit() {
    if (this.child.exitCode !== null) return;
    this.send({ command: 'quit' });
    const quit = await Promise.race([this.exited.then(() => true), new Promise((r) => setTimeout(r, WAIT_MS, false))]);
    if (!quit) this.child.kill('SIGKILL');
  }
}

/**
 * Starts mmc-sim on the data folder `data` with `args`, and resolves once it serves the home screen. `dataDir`,
 * `hcPort`, `fingerprint`, `url` and `overlayUrl` say where. A test that starts one itself quits it.
 */
export async function launchSim(data, args = []) {
  const child = spawn(SIM, ['--data-dir', data, '--port', '0', '--ui-port', '0', ...args], {
    stdio: ['pipe', 'pipe', 'inherit'],
  });
  const sim = new Simulator(child);
  sim.dataDir = data;
  try {
    const control = await sim.event((event) => event.event === 'listening', 'listening line');
    sim.hcPort = control.port;
    sim.fingerprint = control.fingerprint;
    const listening = await sim.event((event) => event.event === 'homeScreen', 'homeScreen line');
    sim.url = listening.url;
    sim.overlayUrl = listening.overlay;
    return sim;
  } catch (error) {
    await sim.quit();
    throw error;
  }
}

/** The loaded home screen and what a test reads from it. */
class Home {
  constructor(page, sim) {
    this.page = page;
    this.sim = sim;
    this.focused = page.locator('#rows .is-focused');
    this.heroTitle = page.locator('#hero-title');
    this.heroLine = page.locator('#hero-line');
    this.nowPlaying = page.locator('#now-playing-text');
    this.status = page.locator('#status');
    this.statusText = page.locator('#status-text');
    this.clock = page.locator('#clock');
    this.pairCard = page.locator('[data-row="pair"]');
    this.notice = page.locator('#rows .notice');
    this.updateNote = page.locator('#rows .update-note');
    this.tiles = page.locator('[data-row="apps"] .tile');
    this.panel = page.locator('#panel');
    this.panelTitle = page.locator('#panel-title');
    this.panelBody = page.locator('#panel-body');
    this.settings = page.locator('#settings');
    this.settingsTitle = page.locator('#settings-title');
    this.settingsFocused = page.locator('#settings .is-focused');
    this.dialog = page.locator('#dialog');
    this.dialogFocused = page.locator('#dialog .is-focused');
  }

  /** Expects the focus ring on exactly one item of Settings, `item`. */
  async expectSettingsFocus(item) {
    await expect(this.settingsFocused).toHaveCount(1);
    await expect(this.settingsFocused).toHaveAttribute('data-item', item);
  }

  /** Moves to the Settings tile, the Apps row's last, and opens Settings. */
  async openSettings() {
    await this.press('Home');
    if ((await this.focused.getAttribute('data-item')) === 'pair') await this.press('ArrowDown');
    for (let i = 0; i < 10 && (await this.focused.getAttribute('data-item')) !== 'app:settings'; i += 1) {
      await this.press('ArrowRight');
    }
    await this.expectFocus('app:settings');
    await this.press('Enter');
    await expect(this.settings).toBeVisible();
  }

  /**
   * Sends `command` to mmc-sim and waits until the page has received the state it leads to. For a change the page does
   * not show at once, such as Home Control dropping during the grace, before a test moves the clock on.
   */
  async change(command) {
    const before = await this.received();
    this.sim.send(command);
    await expect.poll(() => this.received(), { timeout: WAIT_MS }).toBeGreaterThan(before);
  }

  /** How many states the page has received. */
  received() {
    return this.page.evaluate(() => window.__mmcTestStates);
  }

  /** Presses each key in turn. */
  async press(...keys) {
    for (const key of keys) await this.page.keyboard.press(key);
  }

  /** Expects the focus ring on exactly one item, `item`. */
  async expectFocus(item) {
    await expect(this.focused).toHaveCount(1);
    await expect(this.focused).toHaveAttribute('data-item', item);
  }

  /** Expects the status chip to show `link` (unpaired, connecting, connected or unreachable). */
  async expectLink(link) {
    await expect(this.status).toHaveAttribute('data-link', link);
  }

  /** Stops the page's clock now; `run(ms)` then moves it on. */
  async pauseClock() {
    const now = await this.page.evaluate(() => Date.now());
    await this.page.clock.pauseAt(now + 1_000);
  }

  run(ms) {
    return this.page.clock.runFor(ms);
  }
}

/** The overlay page and what a test reads from its keyboard. */
class Overlay {
  constructor(page, sim) {
    this.page = page;
    this.sim = sim;
    this.keyboard = page.locator('#keyboard');
    this.focused = page.locator('#keyboard .is-focused');
    this.label = page.locator('#keyboard-label');
    this.echo = page.locator('#keyboard-echo');
    this.prompt = page.locator('#prompt');
    this.promptFocused = page.locator('#prompt .is-focused');
    this.toast = page.locator('#toast');
  }

  run(ms) {
    return this.page.clock.runFor(ms);
  }

  /** Stops the page's clock now; `run(ms)` then moves it on. */
  async pauseClock() {
    const now = await this.page.evaluate(() => Date.now());
    await this.page.clock.pauseAt(now + 1_000);
  }

  /** Moves the page's clock past the pairing prompt's first second, so that OK answers it. */
  armPrompt() {
    return this.run(PROMPT_ARM_MS);
  }

  /** Opens the keyboard from mmc-sim, as the Mac app's input router or a helper will. */
  async open(fields = {}) {
    this.sim.send({ command: 'keyboard', ...fields });
    await expect(this.keyboard).toBeVisible();
  }

  async expectFocus(id) {
    await expect(this.focused).toHaveCount(1);
    await expect(this.focused).toHaveAttribute('data-key', id);
  }

  /** Moves the focus to the key `id` with the arrows alone: rows first, then along the row. */
  async goTo(id) {
    for (let step = 0; step < 40; step += 1) {
      const where = await this.page.evaluate((target) => {
        const keys = [...document.querySelectorAll('#keyboard [data-key]')];
        const at = (node) => node && { row: Number(node.dataset.row), col: Number(node.dataset.col) };
        return {
          target: at(keys.find((node) => node.dataset.key === target)),
          focused: at(keys.find((node) => node.classList.contains('is-focused'))),
        };
      }, id);
      if (!where.target) throw new Error(`no key ${id} on the keyboard`);
      const { target, focused } = where;
      if (target.row === focused.row && target.col === focused.col) return;
      if (target.row !== focused.row) await this.page.keyboard.press(target.row < focused.row ? 'ArrowUp' : 'ArrowDown');
      else await this.page.keyboard.press(target.col < focused.col ? 'ArrowLeft' : 'ArrowRight');
    }
    throw new Error(`could not reach key ${id}`);
  }

  /** Presses each on-screen key in turn, reaching it with the arrows and pressing OK. */
  async typeOnScreen(...ids) {
    for (const id of ids) {
      await this.goTo(id);
      await this.page.keyboard.press('Enter');
    }
  }

  /** The keyboard lines mmc-sim has printed, without their `event`. */
  keys() {
    return this.sim.events
      .filter((event) => event.event === 'keyboard')
      .map(({ event, ...rest }) => rest);
  }
}

/** Collects a page's errors, console errors and warnings (a CSP refusal included) and dialogs, for the test's end. */
function watchProblems(page) {
  const problems = [];
  page.on('pageerror', (error) => problems.push(`page error: ${error.message}`));
  page.on('console', (message) => {
    if (message.type() !== 'error' && message.type() !== 'warning') return;
    // A resource that failed to load is named only in the message's location.
    const where = message.location()?.url;
    problems.push(`console: ${message.text()}${where ? ` (${where})` : ''}`);
  });
  page.on('dialog', (dialog) => {
    problems.push(`dialog: ${dialog.message()}`);
    dialog.dismiss();
  });
  return problems;
}

export const test = base.extend({
  /** Extra mmc-sim options, such as `['--language', 'de']`. */
  simArgs: [[], { option: true }],
  /** The page clock's start, or null for now. */
  startTime: [null, { option: true }],
  /**
   * Whether mmc-sim finds a pairings file it cannot read: a directory in its place, which no one can read as a file,
   * root included.
   */
  unreadablePairings: [false, { option: true }],
  /** Console messages a test expects, such as a picture the MMC refuses to serve; any other problem fails it. */
  expectedProblems: [[], { option: true }],

  sim: async ({ simArgs, unreadablePairings }, use) => {
    const data = await mkdtemp(path.join(tmpdir(), 'mmc-home-'));
    if (unreadablePairings) await mkdir(path.join(data, 'pairings.json'));
    let sim = null;
    try {
      sim = await launchSim(data, simArgs);
      await use(sim);
    } finally {
      await sim?.quit();
      await rm(data, { recursive: true, force: true });
    }
  },

  home: async ({ page, sim, startTime, expectedProblems }, use) => {
    const problems = watchProblems(page);
    // Counts the states the page receives, for `change`. A test hook only: the page itself is not changed.
    await page.addInitScript(() => {
      window.__mmcTestStates = 0;
      const Source = window.EventSource;
      window.EventSource = class extends Source {
        constructor(...args) {
          super(...args);
          this.addEventListener('message', () => {
            window.__mmcTestStates += 1;
          });
        }
      };
    });
    await page.clock.install(startTime === null ? {} : { time: startTime });
    await page.goto(sim.url);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    await use(new Home(page, sim));
    // Before mmc-sim quits, which ends the event stream.
    expect(problems.filter((problem) => !expectedProblems.some((expected) => expected.test(problem)))).toEqual([]);
  },

  overlay: async ({ page, sim }, use) => {
    const problems = watchProblems(page);
    await page.clock.install();
    await page.goto(sim.overlayUrl);
    await expect(page.locator('body[data-ready]')).toBeAttached();
    await use(new Overlay(page, sim));
    expect(problems).toEqual([]);
  },
});
