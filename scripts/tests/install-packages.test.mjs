// scripts/ci/install-packages.sh, which fetches a CI job's Ubuntu packages within a limit before it installs them
// (docs/dev/ci-and-releases.md), with a stand-in for apt-get that is slow, fails or succeeds as a test says. Run with
// `node --test scripts/tests/*.test.mjs`.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { globSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { test } from 'node:test';

const script = fileURLToPath(new URL('../ci/install-packages.sh', import.meta.url));
const github = fileURLToPath(new URL('../../.github/', import.meta.url));
// The script is for Ubuntu's runners: a Mac has neither timeout nor a sed that takes -i without a suffix.
const onLinux = { skip: process.platform !== 'linux' && 'the script needs GNU timeout and sed' };

const MIRRORS = 'http://azure.example/ubuntu/\tpriority:1\nhttps://archive.example/ubuntu/\tpriority:2\n';
const FIRST_IS_LAST = MIRRORS.replace('priority:1', 'priority:9');

// Notes each run: fetch when told to download only, else install, and whether timeout started it. Then it does what
// the run's word in `plan` says.
const APT_GET = `#!/usr/bin/env bash
run=install
grep -qs 'Download-Only "true"' "$APT_CONFIG" && run=fetch
[[ $(ps -o comm= -p $PPID) == timeout ]] && run+=' within a limit'
echo "$run: $*" >>"$FAKE/runs"
read -r -a plan <"$FAKE/plan"
case \${plan[$(wc -l <"$FAKE/runs") - 1]} in
    slow) sleep 600 ;;
    fails) exit 100 ;;
esac
`;

/**
 * Runs the script on `apt-get install ffmpeg`, whose runs do what `plan` says in turn, with `env` on top and `list` as
 * the list of mirrors. Returns its status and output, apt-get's runs, and what became of the list.
 */
function install(plan, env = {}, list = MIRRORS) {
  const dir = mkdtempSync(join(tmpdir(), 'install-packages-'));
  try {
    writeFileSync(join(dir, 'plan'), `${plan.join(' ')}\n`);
    writeFileSync(join(dir, 'runs'), '');
    writeFileSync(join(dir, 'mirrors'), list);
    writeFileSync(join(dir, 'sudo'), '#!/usr/bin/env bash\nexec "$@"\n', { mode: 0o755 });
    writeFileSync(join(dir, 'apt-get'), APT_GET, { mode: 0o755 });
    const result = spawnSync('bash', [script, 'apt-get', 'install', 'ffmpeg'], {
      env: {
        PATH: `${dir}:${process.env.PATH}`,
        FAKE: dir,
        APT_MIRRORS: join(dir, 'mirrors'),
        RETRY_PAUSE: '0',
        ...env,
      },
      encoding: 'utf8',
      timeout: 60_000,
    });
    return {
      status: result.status,
      output: result.stdout + result.stderr,
      runs: readFileSync(join(dir, 'runs'), 'utf8').split('\n').filter(Boolean),
      mirrors: readFileSync(join(dir, 'mirrors'), 'utf8'),
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const FETCH = 'fetch within a limit: install ffmpeg';
const INSTALL = 'install: install ffmpeg';

test('the packages are fetched within a limit, and then installed without one', onLinux, () => {
  const { status, output, runs, mirrors } = install(['works', 'works']);
  assert.equal(status, 0, output);
  assert.deepEqual(runs, [FETCH, INSTALL]);
  assert.equal(mirrors, MIRRORS);
  assert.equal(output, '');
});

test('a mirror that crawls is stopped at the limit, and the second try asks it last', onLinux, () => {
  const { status, output, runs, mirrors } = install(['slow', 'works', 'works'], { FIRST_LIMIT: '2' });
  assert.equal(status, 0, output);
  assert.deepEqual(runs, [FETCH, FETCH, INSTALL]);
  assert.equal(mirrors, FIRST_IS_LAST);
  assert.match(output, /^::warning::The Ubuntu packages did not all arrive within 2 s\.$/m);
});

test('when an earlier step put the first mirror last, the second try asks it first again', onLinux, () => {
  const { status, output, runs, mirrors } = install(['slow', 'works', 'works'], { FIRST_LIMIT: '2' }, FIRST_IS_LAST);
  assert.equal(status, 0, output);
  assert.deepEqual(runs, [FETCH, FETCH, INSTALL]);
  assert.equal(mirrors, MIRRORS);
});

test('a fetch that fails is tried once more too, also without a list of mirrors', onLinux, () => {
  const { status, output, runs } = install(['fails', 'works', 'works'], { APT_MIRRORS: '/nonexistent' });
  assert.equal(status, 0, output);
  assert.deepEqual(runs, [FETCH, FETCH, INSTALL]);
  assert.match(output, /^::warning::The Ubuntu packages could not all be fetched \(exit status 100\)\.$/m);
});

test('packages that do not arrive in two tries fail the step with the reason, and nothing is installed', onLinux, () => {
  const slow = 'The mirrors are slow: run the job again.';
  const failed = 'The log above says why.';
  for (const [plan, reason] of [
    [['slow', 'slow'], slow],
    [['fails', 'fails'], failed],
    [['slow', 'fails'], failed],
  ]) {
    const { status, output, runs } = install(plan, { FIRST_LIMIT: '2', SECOND_LIMIT: '2' });
    assert.equal(status, 1, output);
    assert.deepEqual(runs, [FETCH, FETCH]);
    const errors = output.split('\n').filter((line) => line.startsWith('::error::'));
    assert.deepEqual(errors, [`::error::The Ubuntu packages did not arrive in two tries. ${reason}`]);
  }
});

test('an installation that fails fails the step', onLinux, () => {
  const { status, runs } = install(['works', 'fails']);
  assert.equal(status, 100);
  assert.deepEqual(runs, [FETCH, INSTALL]);
});

test('every step that installs Ubuntu packages does so through the script', () => {
  const steps = globSync('**/*.yml', { cwd: github }).flatMap((file) =>
    readFileSync(join(github, file), 'utf8')
      .replace(/^\s*#.*\n/gm, '')
      .split(/^\s*- (?=(?:name|uses|run|id):)/m)
      .filter((step) => /apt-get\s.*install|apt\s+install|install-deps|--with-deps/.test(step))
      .map((step) => ({ file, step })),
  );
  assert.ok(steps.length >= 2, 'the browser and ffmpeg steps are found');
  for (const { file, step } of steps) assert.match(step, /scripts\/ci\/install-packages\.sh/, `${file}: ${step}`);
});
