// The shell scripts CI decides with (docs/dev/ci-and-releases.md): which commit subjects pass, and which changes count
// as documentation only. Run with `node --test scripts/tests`.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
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
