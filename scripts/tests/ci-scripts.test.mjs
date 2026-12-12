// The shell scripts CI decides with (docs/dev/ci-and-releases.md): which commit subjects pass, which changes count as
// documentation only, and which version a run builds and whether it releases it. Run with `node --test scripts/tests`.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const script = (name) => fileURLToPath(new URL(`../${name}`, import.meta.url));

/** Runs a script with `input` on its standard input. */
function run(name, input) {
  const result = spawnSync('bash', [script(name)], { input, encoding: 'utf8' });
  return { status: result.status, output: result.stdout + result.stderr };
}

test('commit subjects that follow Conventional Commits pass', () => {
  const subjects = [
    'feat: add jellyfin.v1',
    'fix(mac): let the Jellyfin surface stay on a plain-http server',
    'feat(protocol)!: rename a field',
    'perf: cache the build folder',
    'docs: design the CI overhaul',
    'test: cover the panel',
    'refactor: split signing out',
    'build: pin swift-nio',
    'ci: run Chromium',
    'chore: tidy',
    'revert: undo the cache',
    'Revert "feat: add jellyfin.v1"',
  ];
  const { status, output } = run('check-commits.sh', `${subjects.join('\n')}\n`);
  assert.equal(status, 0, output);
  assert.match(output, /Every commit message follows Conventional Commits/);
});

test('every other subject is named, and the check fails', () => {
  const bad = [
    'Add jellyfin',
    'feature: add jellyfin',
    'feat:add jellyfin',
    'feat: ',
    'feat(): empty scope',
    'Feat: capital type',
    'Merge branch main',
    'Revert feat: unquoted',
  ];
  const { status, output } = run('check-commits.sh', [...bad, 'fix: a good one'].join('\n'));
  assert.equal(status, 1);
  for (const subject of bad) assert.ok(output.includes(`Not a Conventional Commit: ${subject}`), subject);
  assert.ok(!output.includes('Not a Conventional Commit: fix: a good one'));
  assert.ok(output.includes(`${bad.length} commit message`), output);
});

test('a last subject without a newline is checked too', () => {
  assert.equal(run('check-commits.sh', 'fix: ok\nbad subject').status, 1);
  assert.equal(run('check-commits.sh', '').status, 0);
});

test('documentation alone changes nothing CI builds', () => {
  const files = [
    'docs/superpowers/specs/2026-12-10-ci-and-releases-design.md',
    'docs/protocol/v1/README.md',
    'README.md',
    'CONTRIBUTING.md',
    'LICENSE',
    '.github/ISSUE_TEMPLATE/bug.md',
    '.github/pull_request_template.md',
  ];
  assert.equal(run('code-changed.sh', files.join('\n')).output.trim(), 'false');
});

test('code, the protocol fixtures, the workflow and unknown changes count as code', () => {
  for (const files of [
    ['README.md', 'Sources/MMCHome/HomeHost.swift'],
    ['docs/protocol/v1/fixtures/welcome.json'],
    ['.github/workflows/ci.yml'],
    ['scripts/code-changed.sh'],
    ['Tests/HomeUI/README.md'],
    ['Package.resolved'],
  ]) {
    assert.equal(run('code-changed.sh', files.join('\n')).output.trim(), 'true', files.join(', '));
  }
  // No list at all: when in doubt, CI runs.
  assert.equal(run('code-changed.sh', '').output.trim(), 'true');
  assert.equal(run('code-changed.sh', '\n  \n').output.trim(), 'true');
});

/**
 * Runs scripts/ci/plan-version.sh as the version job does, with only `env` and empty output files around it, in `cwd`.
 * Returns its outputs as an object, the keys it wrote in order, and its summary.
 */
function plan(env, cwd = undefined) {
  const dir = mkdtempSync(join(tmpdir(), 'plan-version-'));
  try {
    const files = { GITHUB_OUTPUT: join(dir, 'output'), GITHUB_STEP_SUMMARY: join(dir, 'summary') };
    for (const file of Object.values(files)) writeFileSync(file, '');
    const result = spawnSync('bash', [script('ci/plan-version.sh')], {
      cwd,
      env: { PATH: process.env.PATH, ...files, ...env },
      encoding: 'utf8',
    });
    const lines = readFileSync(files.GITHUB_OUTPUT, 'utf8').split('\n').filter(Boolean);
    const pairs = lines.map((line) => /^([\w-]+)=(.*)$/.exec(line).slice(1));
    return {
      status: result.status,
      log: result.stdout + result.stderr,
      keys: pairs.map(([key]) => key),
      outputs: Object.fromEntries(pairs),
      summary: readFileSync(files.GITHUB_STEP_SUMMARY, 'utf8'),
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

/** Asserts that the plan wrote each of the version job's outputs once, with these values. */
function assertOutputs(result, expected) {
  assert.equal(result.status, 0, result.log);
  assert.deepEqual([...result.keys].sort(), ['previous', 'releasable', 'release', 'version'], result.keys.join(', '));
  assert.deepEqual(result.outputs, expected);
}

test('with nothing releasable, the version stays the last release, or 0.0.0 before the first', () => {
  let result = plan({ SKIPPED: 'true', NEXT: '', PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
  assertOutputs(result, { previous: 'v0.3.2', release: 'false', releasable: 'false', version: '0.3.2' });
  assert.match(result.summary, /^No releasable commits since v0\.3\.2: nothing will be released\.$/m);

  result = plan({ SKIPPED: 'true', NEXT: '', PREVIOUS_TAG: '' });
  assertOutputs(result, { previous: '', release: 'false', releasable: 'false', version: '0.0.0' });
  assert.match(result.summary, /since the start/);
});

test('a feat raises the minor version, and a pull request only says what merging would release', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '0.4.0', PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'false' });
  assertOutputs(result, { previous: 'v0.3.2', release: 'false', releasable: 'true', version: '0.4.0' });
  assert.equal(result.summary, 'Merging this would release v0.4.0 (now v0.3.2).\n');
});

test('on main the next version is released', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '0.4.0', PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
  assertOutputs(result, { previous: 'v0.3.2', release: 'true', releasable: 'true', version: '0.4.0' });
  assert.equal(result.summary, 'Releasing v0.4.0 (was v0.3.2).\n');
});

test('below 1.0 a breaking change raises the minor version, and the summary says so', () => {
  for (const [previous, expected] of [
    ['v0.3.2', '0.4.0'],
    ['v0.9.4', '0.10.0'],
    ['v0.0.3', '0.1.0'],
  ]) {
    const result = plan({ SKIPPED: 'false', NEXT: '1.0.0', PREVIOUS_TAG: previous, ON_MAIN: 'true' });
    assertOutputs(result, { previous, release: 'true', releasable: 'true', version: expected });
    assert.ok(
      result.summary.includes(`Below 1.0 a breaking change raised the minor version: v${expected}, not v1.0.0.`),
      result.summary,
    );
    assert.ok(result.summary.includes(`Releasing v${expected} (was ${previous}).`), result.summary);
  }
});

test('the first release is 0.1.0, after a breaking change too', () => {
  for (const next of ['0.1.0', '1.0.0']) {
    const result = plan({ SKIPPED: 'false', NEXT: next, PREVIOUS_TAG: '', ON_MAIN: 'false' });
    assertOutputs(result, { previous: '', release: 'false', releasable: 'true', version: '0.1.0' });
    assert.ok(result.summary.includes('Merging this would release v0.1.0 (now no release).'), result.summary);
  }
});

test('from 1.0 on, the next version is taken as the action worked it out', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '2.0.0', PREVIOUS_TAG: 'v1.2.0', ON_MAIN: 'true' });
  assertOutputs(result, { previous: 'v1.2.0', release: 'true', releasable: 'true', version: '2.0.0' });
  assert.equal(result.summary, 'Releasing v2.0.0 (was v1.2.0).\n');
});

test('a next version that is not major.minor.patch fails, and nothing is decided', () => {
  for (const next of ['', '0.4', 'v0.4.0', '0.4.0-rc.0', '1.0.0\nrelease=true', '0.4.0 ']) {
    const result = plan({ SKIPPED: 'false', NEXT: next, PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
    assert.equal(result.status, 1, JSON.stringify(next));
    assert.ok(result.log.includes('is not major.minor.patch'), result.log);
    assert.deepEqual(result.keys, ['previous'], JSON.stringify(next));
    assert.equal(result.summary, '');
  }
});

test('a last release that is not major.minor.patch fails when a breaking change would raise its minor version', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '1.0.0', PREVIOUS_TAG: 'v0.3', ON_MAIN: 'true' });
  assert.equal(result.status, 1, result.log);
  assert.ok(result.log.includes('The last release, "v0.3", is not major.minor.patch.'), result.log);
  assert.deepEqual(result.keys, ['previous']);
});

test('without PREVIOUS_TAG the last release is read from the tags', () => {
  const repo = mkdtempSync(join(tmpdir(), 'plan-version-repo-'));
  try {
    // A repository of its own, with no configuration from this machine: the test never depends on this one's tags.
    const env = {
      PATH: process.env.PATH,
      HOME: repo,
      GIT_CONFIG_GLOBAL: '/dev/null',
      GIT_CONFIG_NOSYSTEM: '1',
      GIT_AUTHOR_NAME: 'test',
      GIT_AUTHOR_EMAIL: 'test@example.invalid',
      GIT_COMMITTER_NAME: 'test',
      GIT_COMMITTER_EMAIL: 'test@example.invalid',
    };
    const git = (...args) => {
      const result = spawnSync('git', args, { cwd: repo, env, encoding: 'utf8' });
      assert.equal(result.status, 0, result.stderr);
    };
    git('init', '--quiet');
    git('commit', '--quiet', '--allow-empty', '--message', 'feat: one');
    const inputs = { SKIPPED: 'false', NEXT: '0.1.0', ON_MAIN: 'false' };
    assertOutputs(plan({ ...env, ...inputs }, repo), {
      previous: '',
      release: 'false',
      releasable: 'true',
      version: '0.1.0',
    });

    git('tag', '--annotate', 'v0.3.2', '--message', 'v0.3.2');
    git('tag', 'not-a-release');
    git('commit', '--quiet', '--allow-empty', '--message', 'feat!: two');
    assertOutputs(plan({ ...env, ...inputs, NEXT: '1.0.0' }, repo), {
      previous: 'v0.3.2',
      release: 'false',
      releasable: 'true',
      version: '0.4.0',
    });
    // An empty PREVIOUS_TAG is no release yet, whatever the tags say.
    assert.equal(plan({ ...env, ...inputs, PREVIOUS_TAG: '' }, repo).outputs.previous, '');
  } finally {
    rmSync(repo, { recursive: true, force: true });
  }
});
