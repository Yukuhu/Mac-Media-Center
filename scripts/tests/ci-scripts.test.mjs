// The shell scripts CI decides with (docs/dev/ci-and-releases.md): which commit subjects pass, which changes count as
// documentation only, and which version a run builds and whether it releases it. Run with
// `node --test scripts/tests/*.test.mjs`: given a folder, Node takes it for a module.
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

/** An environment for git with no configuration from this machine, so that a test never depends on it. */
function gitEnvironment(home) {
  return {
    PATH: process.env.PATH,
    HOME: home,
    GIT_CONFIG_GLOBAL: '/dev/null',
    GIT_CONFIG_NOSYSTEM: '1',
    GIT_AUTHOR_NAME: 'test',
    GIT_AUTHOR_EMAIL: 'test@example.invalid',
    GIT_COMMITTER_NAME: 'test',
    GIT_COMMITTER_EMAIL: 'test@example.invalid',
  };
}

/** Runs git in `cwd`, failing the test if it fails. */
function git(cwd, ...args) {
  const result = spawnSync('git', args, { cwd, env: gitEnvironment(cwd), encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
}

/**
 * Runs scripts/ci/plan-version.sh as the version job does, with only `env` and empty output files around it, in `cwd`,
 * else in a repository with no tags: the script reads the tags, and never this repository's. OLD_VERSION, the version
 * the action counted from, is PREVIOUS_TAG's unless `env` gives it. Returns the script's outputs as an object, the keys
 * it wrote in order, and its summary.
 */
function plan(env, cwd = undefined) {
  const dir = mkdtempSync(join(tmpdir(), 'plan-version-'));
  try {
    if (cwd === undefined) git(dir, 'init', '--quiet');
    const files = { GITHUB_OUTPUT: join(dir, 'output'), GITHUB_STEP_SUMMARY: join(dir, 'summary') };
    for (const file of Object.values(files)) writeFileSync(file, '');
    const counted = env.PREVIOUS_TAG === undefined ? {} : { OLD_VERSION: env.PREVIOUS_TAG.replace(/^v/, '') };
    const result = spawnSync('bash', [script('ci/plan-version.sh')], {
      cwd: cwd ?? dir,
      env: { ...gitEnvironment(dir), ...files, ...counted, ...env },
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

/** Asserts that the plan failed with `message`, having decided nothing. */
function assertRefused(result, message, what) {
  assert.equal(result.status, 1, `${what}: ${result.log}`);
  assert.ok(result.log.includes(message), `${what}: ${result.log}`);
  assert.deepEqual(result.keys, ['previous'], what);
  assert.equal(result.summary, '', what);
}

test('with nothing releasable, the version stays the last release, or 0.0.0 before the first', () => {
  let result = plan({ SKIPPED: 'true', NEXT: '', PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
  assertOutputs(result, { previous: 'v0.3.2', release: 'false', releasable: 'false', version: '0.3.2' });
  assert.match(result.summary, /^No releasable commits since v0\.3\.2: nothing will be released\.$/m);

  result = plan({ SKIPPED: 'true', NEXT: '', PREVIOUS_TAG: '' });
  assertOutputs(result, { previous: '', release: 'false', releasable: 'false', version: '0.0.0' });
  assert.match(result.summary, /since the start/);
});

test('anything but SKIPPED false releases nothing, and anything but ON_MAIN true only says what merging would', () => {
  for (const skipped of [{}, { SKIPPED: '' }, { SKIPPED: 'False' }]) {
    const result = plan({ ...skipped, NEXT: '0.4.0', PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
    assertOutputs(result, { previous: 'v0.3.2', release: 'false', releasable: 'false', version: '0.3.2' });
  }
  for (const onMain of [{}, { ON_MAIN: '' }, { ON_MAIN: 'TRUE' }]) {
    const result = plan({ SKIPPED: 'false', NEXT: '0.4.0', PREVIOUS_TAG: 'v0.3.2', ...onMain });
    assertOutputs(result, { previous: 'v0.3.2', release: 'false', releasable: 'true', version: '0.4.0' });
  }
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

test('the first release is 0.1.0, which the action gives without a tag whatever the commits', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '0.1.0', PREVIOUS_TAG: '', ON_MAIN: 'false' });
  assertOutputs(result, { previous: '', release: 'false', releasable: 'true', version: '0.1.0' });
  assert.ok(result.summary.includes('Merging this would release v0.1.0 (now no release).'), result.summary);
});

test('from 1.0 on, the next version is taken as the action worked it out', () => {
  const result = plan({ SKIPPED: 'false', NEXT: '2.0.0', PREVIOUS_TAG: 'v1.2.0', ON_MAIN: 'true' });
  assertOutputs(result, { previous: 'v1.2.0', release: 'true', releasable: 'true', version: '2.0.0' });
  assert.equal(result.summary, 'Releasing v2.0.0 (was v1.2.0).\n');
});

test('a next version that is not major.minor.patch fails, and nothing is decided', () => {
  for (const next of ['', '0.4', 'v0.4.0', '0.4.0-rc.0', '1.0.0\nrelease=true', '0.4.0 ']) {
    const result = plan({ SKIPPED: 'false', NEXT: next, PREVIOUS_TAG: 'v0.3.2', ON_MAIN: 'true' });
    assertRefused(result, 'is not major.minor.patch', JSON.stringify(next));
  }
});

test('a next version that does not follow the last release fails, a lower one too', () => {
  for (const [previous, nexts] of [
    ['v0.3.2', ['0.2.0', '0.3.2', '0.3.4', '0.4.1', '0.5.0', '1.1.0', '2.0.0', '00.4.0']],
    ['v1.2.0', ['1.2.0', '1.1.0', '1.3.1', '3.0.0']],
    // Without a tag the action gives 0.1.0, a breaking change or not.
    ['', ['1.0.0', '0.2.0', '0.0.1']],
  ]) {
    for (const next of nexts) {
      const result = plan({ SKIPPED: 'false', NEXT: next, PREVIOUS_TAG: previous, ON_MAIN: 'true' });
      assertRefused(result, `The next version, ${next}, does not follow the last release`, `${previous} -> ${next}`);
    }
  }
});

test('a last release that is not major.minor.patch fails, with releasable commits or without', () => {
  for (const previous of ['v0.3', 'v1-experiment', 'v1.0.0-rc.1', 'v0.03.2', '0.3.2', 'v0.3.2 ']) {
    for (const skipped of ['true', 'false']) {
      const result = plan({ SKIPPED: skipped, NEXT: '0.4.0', PREVIOUS_TAG: previous, ON_MAIN: 'true' });
      assertRefused(result, `The last release, "${previous}", is not major.minor.patch.`, `${previous} ${skipped}`);
    }
  }
});

test('the last release must be the one the action counted from', () => {
  // A commit message can read like git log's tags, which is where the action finds the last release: here it counted
  // from v0.1.0, past v0.3.2, and its next version would be lower than the last release.
  for (const [previous, counted, next] of [
    ['v0.3.2', '0.1.0', '0.2.0'],
    ['v0.3.2', '', '0.1.0'],
    ['', '0.3.2', '0.4.0'],
  ]) {
    for (const skipped of ['true', 'false']) {
      const inputs = { SKIPPED: skipped, NEXT: next, ON_MAIN: 'true' };
      const result = plan({ ...inputs, OLD_VERSION: counted, PREVIOUS_TAG: previous });
      assertRefused(result, 'The action counted the commits since', `${previous} ${counted} ${skipped}`);
    }
  }
  // Unset, as it would be if the action stopped setting it.
  assertRefused(plan({ SKIPPED: 'false', NEXT: '0.4.0', PREVIOUS_TAG: 'v0.3.2', OLD_VERSION: undefined }),
    'The action counted the commits since the start, but the last release is v0.3.2', 'without OLD_VERSION');
});

/** A repository of its own in a new folder, with no configuration from this machine, and `git` run in it. */
function repository() {
  const dir = mkdtempSync(join(tmpdir(), 'plan-version-repo-'));
  git(dir, 'init', '--quiet', '--initial-branch', 'main');
  return { dir, git: (...args) => git(dir, ...args), env: gitEnvironment(dir) };
}

test('without PREVIOUS_TAG the last release is read from the tags that are releases', () => {
  const repo = repository();
  try {
    repo.git('commit', '--quiet', '--allow-empty', '--message', 'feat: one');
    const inputs = { SKIPPED: 'false', NEXT: '0.1.0', OLD_VERSION: '', ON_MAIN: 'false' };
    assertOutputs(plan({ ...repo.env, ...inputs }, repo.dir), {
      previous: '',
      release: 'false',
      releasable: 'true',
      version: '0.1.0',
    });

    repo.git('tag', '--annotate', 'v0.3.2', '--message', 'v0.3.2');
    repo.git('commit', '--quiet', '--allow-empty', '--message', 'feat!: two');
    // Nearer than the release: without --match, git describe would take it.
    repo.git('tag', 'not-a-release');
    assertOutputs(plan({ ...repo.env, ...inputs, NEXT: '1.0.0', OLD_VERSION: '0.3.2' }, repo.dir), {
      previous: 'v0.3.2',
      release: 'false',
      releasable: 'true',
      version: '0.4.0',
    });
    // An empty PREVIOUS_TAG is no release yet, whatever the tags say.
    assertOutputs(plan({ ...repo.env, ...inputs, PREVIOUS_TAG: '' }, repo.dir), {
      previous: '',
      release: 'false',
      releasable: 'true',
      version: '0.1.0',
    });
  } finally {
    rmSync(repo.dir, { recursive: true, force: true });
  }
});

test("a version that is a tag already, outside the commit's history, fails on main and on a pull request", () => {
  const repo = repository();
  try {
    repo.git('commit', '--quiet', '--allow-empty', '--message', 'feat: one');
    repo.git('tag', '--annotate', 'v0.3.2', '--message', 'v0.3.2');
    repo.git('switch', '--quiet', '--create', 'elsewhere');
    repo.git('commit', '--quiet', '--allow-empty', '--message', 'feat: two');
    repo.git('tag', '--annotate', 'v0.4.0', '--message', 'v0.4.0');
    repo.git('switch', '--quiet', 'main');
    repo.git('commit', '--quiet', '--allow-empty', '--message', 'feat!: three');
    for (const next of ['0.4.0', '1.0.0']) {
      for (const onMain of ['true', 'false']) {
        const result = plan({ ...repo.env, SKIPPED: 'false', NEXT: next, OLD_VERSION: '0.3.2', ON_MAIN: onMain },
          repo.dir);
        assertRefused(result, 'v0.4.0 is a tag already', `${next} ${onMain}`);
      }
    }
    assertOutputs(plan({ ...repo.env, SKIPPED: 'false', NEXT: '0.3.3', OLD_VERSION: '0.3.2', ON_MAIN: 'true' },
      repo.dir), { previous: 'v0.3.2', release: 'true', releasable: 'true', version: '0.3.3' });
  } finally {
    rmSync(repo.dir, { recursive: true, force: true });
  }
});
