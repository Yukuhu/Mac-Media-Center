// The weekly fixture check against Home Control (.github/workflows/home-control.yml, docs/dev/ci-and-releases.md): what
// starts it, what it may do and what it runs. Read as text, as workflow.test.mjs reads ci.yml, whose helpers a test
// file cannot share. Run with `node --test scripts/tests/*.test.mjs`.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');
const workflow = read('../../.github/workflows/home-control.yml');
const ci = read('../../.github/workflows/ci.yml');

/** A file's lines without comment lines and blank ones. */
const code = (text) => text.split('\n').filter((line) => line.trim() && !/^\s*#/.test(line));

/** The lines under a top-level key, or undefined if it has none. */
function topLevel(text, key) {
  const lines = code(text);
  const at = lines.indexOf(`${key}:`);
  if (at < 0) return undefined;
  const end = lines.findIndex((line, index) => index > at && /^\S/.test(line));
  return lines.slice(at + 1, end < 0 ? undefined : end);
}

/** Every step, as its lines from its key column on: `uses: …`, and `  persist-credentials: false` under `with:`. */
function steps(text) {
  const found = [];
  let inSteps = false;
  for (const line of code(text)) {
    if (/^ {4}steps:\s*$/.test(line)) inSteps = true;
    else if (!/^ {6}/.test(line)) inSteps = false;
    else if (inSteps && /^ {6}- /.test(line)) found.push([line.slice(8)]);
    else if (inSteps) found.at(-1).push(line.slice(8));
  }
  return found.map((lines) => lines.join('\n'));
}

/** A step's key, without a comment after its value; for a block value (`|`), the deeper lines, from its column on. */
function key(step, name, indent = '') {
  const lines = step.split('\n');
  const at = lines.findIndex((line) => line.startsWith(`${indent}${name}:`));
  if (at < 0) return undefined;
  const value = lines[at].slice(`${indent}${name}:`.length).replace(/\s+#.*$/, '').trim();
  if (value !== '|') return value;
  const deeper = lines.slice(at + 1);
  const end = deeper.findIndex((line) => !line.startsWith(`${indent}  `));
  return deeper.slice(0, end < 0 ? undefined : end).map((line) => line.slice(indent.length + 2)).join('\n');
}

/** Every action a workflow uses, as `owner/name@ref # comment`. */
const actions = (text) => code(text).map((line) => /^\s*(?:- )?uses:\s*(.+?)\s*$/.exec(line)?.[1]).filter(Boolean);

test('it runs once a week, off the hour, and by hand, never for a pull request or a push', () => {
  const on = topLevel(workflow, 'on');
  assert.ok(on, '"on:" is not a block of triggers');
  const triggers = on.filter((line) => /^ {2}\S/.test(line)).map((line) => line.trim().replace(/:.*$/, ''));
  assert.deepEqual(triggers.sort(), ['schedule', 'workflow_dispatch']);
  const crons = on.map((line) => /^\s+- cron:\s*'([^']+)'\s*$/.exec(line)?.[1]).filter(Boolean);
  assert.equal(crons.length, 1, `one schedule, not ${crons.length}`);
  const [minute, hour, day, month, weekday] = crons[0].split(/\s+/);
  assert.match(minute, /^[1-5]?\d$/);
  assert.notEqual(Number(minute), 0, 'it runs on the hour');
  assert.match(hour, /^\d+$/);
  assert.deepEqual([day, month], ['*', '*']);
  assert.match(weekday, /^[0-6]$/, 'it runs on more than one day of the week');
});

test('it grants no write permission', () => {
  assert.deepEqual(topLevel(workflow, 'permissions'), ['  contents: read']);
  // The top-level permissions are the only ones: a job of its own could grant more.
  const permissions = code(workflow).filter((line) => /^\s*permissions\s*:/.test(line));
  assert.deepEqual(permissions, ['permissions:']);
  assert.ok(!code(workflow).some((line) => /\bwrite(-all)?\b/.test(line.replace(/\s+#.*$/, ''))), 'something writes');
});

test("every checkout leaves no credentials, and Home Control's is only the fixtures the script compares", () => {
  const checkouts = steps(workflow).filter((step) => key(step, 'uses')?.startsWith('actions/checkout@'));
  assert.equal(checkouts.length, 2, 'this repository and Home Control');
  for (const checkout of checkouts) {
    assert.equal(key(checkout, 'persist-credentials', '  '), 'false', checkout);
  }
  const homeControl = checkouts.find((step) => key(step, 'repository', '  ') === 'Yukuhu/home-control');
  assert.ok(homeControl, 'no step checks out Home Control');
  assert.equal(key(homeControl, 'ref', '  '), 'main');
  const theirs = /^theirs="\$1\/([^"]+)"$/m.exec(read('../check-fixtures.sh'))?.[1];
  assert.ok(theirs, "scripts/check-fixtures.sh no longer names Home Control's copy as it did");
  assert.equal(key(homeControl, 'sparse-checkout', '  '), theirs);
  const path = key(homeControl, 'path', '  ');
  const compare = steps(workflow).find((step) => key(step, 'name') === 'Compare the fixtures');
  assert.match(key(compare, 'run'), new RegExp(`^scripts/check-fixtures\\.sh ${path} \\|\\| status=\\$\\?$`, 'm'));
});

test('its actions are pinned by commit, as ci.yml pins them', () => {
  const pinned = new Map(actions(ci).map((use) => [use.replace(/@.*$/, ''), use]));
  assert.ok(actions(workflow).length > 0);
  for (const use of actions(workflow)) {
    assert.match(use, /^[\w.-]+\/[\w./-]+@[0-9a-f]{40} # v\S+$/, `${use} is not pinned by commit, with its version`);
    const name = use.replace(/@.*$/, '');
    if (pinned.has(name)) assert.equal(use, pinned.get(name), `${name} is pinned other than in ci.yml`);
  }
});

test('the comparison fails as the script does, and its error says why', (t) => {
  const run = key(steps(workflow).find((step) => key(step, 'name') === 'Compare the fixtures'), 'run');
  const work = mkdtempSync(join(tmpdir(), 'home-control-workflow-'));
  t.after(() => rmSync(work, { recursive: true, force: true }));
  mkdirSync(join(work, 'scripts'));
  copyFileSync(fileURLToPath(new URL('../check-fixtures.sh', import.meta.url)), join(work, 'scripts/check-fixtures.sh'));
  const ours = join(work, 'docs/protocol/v1/fixtures');
  const theirs = join(work, 'home-control/protocols/src/testFixtures/resources/fixtures/mac/v1');
  for (const dir of [ours, theirs]) {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'ping.json'), '{"type":"ping"}\n');
  }
  const compare = () => {
    writeFileSync(join(work, 'summary.md'), '');
    return spawnSync('bash', ['-eo', 'pipefail', '-c', run], {
      cwd: work,
      encoding: 'utf8',
      env: { PATH: process.env.PATH, COMMIT: 'abc123', GITHUB_STEP_SUMMARY: join(work, 'summary.md') },
    });
  };

  const same = compare();
  assert.equal(same.status, 0, same.stdout + same.stderr);
  assert.match(readFileSync(join(work, 'summary.md'), 'utf8'), /match Home Control's main at abc123/);

  writeFileSync(join(theirs, 'ping.json'), '{"type":"pong"}\n');
  const differ = compare();
  assert.equal(differ.status, 1, differ.stdout + differ.stderr);
  assert.match(differ.stdout, /^::error::The fixtures differ from Home Control's main at abc123 \(exit status 1/m);

  rmSync(theirs, { recursive: true });
  const missing = compare();
  assert.equal(missing.status, 2, missing.stdout + missing.stderr);
  assert.match(missing.stdout, /^::error::The fixtures could not be compared .* \(exit status 2;/m);
});
