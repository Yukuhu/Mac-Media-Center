// The workflow's rules that a run shows only once it needs them (docs/dev/ci-and-releases.md). The workflow is read as
// text: the job that runs these tests has no YAML parser. Run with `node --test scripts/tests/*.test.mjs`.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFileSync, statSync } from 'node:fs';
import { test } from 'node:test';

const workflow = readFileSync(new URL('../../.github/workflows/ci.yml', import.meta.url), 'utf8');

/**
 * Every job's steps, each as the keys it sets, with the lines of a block value or a mapping (`with:`, `env:`) joined.
 * Not a YAML parser: enough of one for this workflow's layout, where a job is two spaces in under `jobs:`, its steps
 * six, their keys eight, and the lines of a block value (`|`, `>-`) or a mapping deeper still.
 */
function jobSteps(text) {
  const lines = text.split('\n');
  const jobs = new Map();
  let steps = null;
  let step = null;
  let block = null;
  for (const line of lines.slice(lines.indexOf('jobs:') + 1)) {
    if (/^\s*(#.*)?$/.test(line)) continue;
    let match;
    if ((match = /^ {2}([\w-]+):\s*$/.exec(line))) {
      steps = [];
      jobs.set(match[1], steps);
      step = block = null;
    } else if (steps && (match = /^ {6}- ([\w-]+):\s*(.*)$/.exec(line))) {
      step = {};
      steps.push(step);
      block = set(step, match[1], match[2]);
    } else if (step && (match = /^ {8}([\w-]+):\s*(.*)$/.exec(line))) {
      block = set(step, match[1], match[2]);
    } else if (step && block && line.startsWith(' '.repeat(10))) {
      step[block] += `${step[block] ? '\n' : ''}${line.trim()}`;
    }
  }
  return jobs;
}

/**
 * Every job's own lines, from its id two spaces in to the next job's, comment lines left out: what its keys
 * (`needs:`, `if:`, `runs-on:`, `environment:`) say is read from these.
 */
function jobBlocks(text) {
  const lines = text.split('\n');
  const jobs = new Map();
  let block = null;
  for (const line of lines.slice(lines.indexOf('jobs:') + 1)) {
    if (/^\s*#/.test(line)) continue;
    const match = /^ {2}([\w-]+):\s*$/.exec(line);
    if (match) {
      block = [];
      jobs.set(match[1], block);
    } else if (block) {
      block.push(line);
    }
  }
  return new Map([...jobs].map(([name, block]) => [name, block.join('\n')]));
}

/**
 * A job's key four spaces in, as its value on that line without a comment, or, for a block mapping or list (an empty
 * value), the deeper lines under it, trimmed and joined.
 */
function jobKey(block, key) {
  const lines = block.split('\n');
  const at = lines.findIndex((line) => line.startsWith(`    ${key}:`));
  if (at < 0) return undefined;
  const value = lines[at].slice(`    ${key}:`.length).replace(/\s+#.*$/, '').trim();
  if (value) return value;
  const deeper = [];
  for (const line of lines.slice(at + 1)) {
    if (!/^ {6}/.test(line) && line.trim()) break;
    if (line.trim()) deeper.push(line.trim());
  }
  return deeper.join('\n');
}

/** The environment a job is in, whichever way it is written: `release`, `{name: release, …}` or a block mapping. */
function environmentOf(block) {
  const value = jobKey(block, 'environment');
  if (value === undefined) return null;
  return /(?:^|[{,\n]\s*)name:\s*([\w-]+)/.exec(value)?.[1] ?? value;
}

/** The jobs a job needs, whichever way it is written: `x`, `[x, y]` or a block list. */
function needsOf(block) {
  const value = jobKey(block, 'needs') ?? '';
  return value.replace(/^\[|\]$/g, '').split(/[,\n]/).map((need) => need.replace(/^-\s*/, '').trim()).filter(Boolean);
}

/**
 * Sets a step's key, without a comment after its value, and returns the key if its value is a block or a mapping that
 * the next, deeper lines hold.
 */
function set(step, key, value) {
  const isBlock = /^([|>][-+]?)?$/.test(value);
  step[key] = isBlock ? '' : value.replace(/\s+#.*$/, '');
  return isBlock ? key : null;
}

test('a step for a failed test run runs only when the tests failed, never after a failed build', () => {
  const after = {};
  for (const [job, steps] of jobSteps(workflow)) {
    steps.forEach((step, index) => {
      if (!/\bfailure\(\)/.test(step.if ?? '')) return;
      const name = `${job}: ${step.name}`;
      // failure() alone holds after any failed step, a failed build too: the tests then never ran, and what a step
      // finds is what the build cache restored, an older commit's test binary.
      const id = /\bsteps\.([\w-]+)\.outcome == 'failure'/.exec(step.if)?.[1];
      assert.ok(id, `${name} runs after any failed step: name the one it is for, with steps.<id>.outcome`);
      const failed = steps.slice(0, index).find((earlier) => earlier.id === id);
      assert.ok(failed, `${name} waits on ${id}, which no earlier step of ${job} is`);
      after[name] = failed.name;
    });
  }
  // The macOS job's crash report and its run one test at a time are for the test run, not for the build before it.
  assert.equal(after["macos: Print the crashed test process's stack"], 'Run the tests');
  assert.equal(after['macos: Run the tests one at a time, to name the one that crashed'], 'Run the tests');
});

test('the version is decided by scripts/ci/plan-version.sh, from the action and every tag', () => {
  const steps = jobSteps(workflow).get('version');
  // The script reads the last release with git describe: the checkout has every commit and tag.
  const checkout = steps.find((step) => step.uses?.startsWith('actions/checkout@'));
  assert.match(checkout.with, /^fetch-depth: 0$/m);
  const plan = steps.find((step) => step.id === 'plan');
  assert.match(plan.run, /^scripts\/ci\/plan-version\.sh$/m);
  // Its inputs come in through the environment, never written into the script.
  assert.ok(!plan.run.includes('${{'), plan.run);
  assert.match(plan.env, /^SKIPPED: \$\{\{ steps\.next\.outputs\.skipped \}\}$/m);
  assert.match(plan.env, /^NEXT: \$\{\{ steps\.next\.outputs\.version \}\}$/m);
  // The version the action counted from, which the script checks against the tags.
  assert.match(plan.env, /^OLD_VERSION: \$\{\{ steps\.next\.outputs\.old_version \}\}$/m);
  // Only a push to main releases.
  assert.match(plan.env, /^ON_MAIN: \$\{\{ github\.event_name == 'push' && github\.ref == 'refs\/heads\/main' \}\}$/m);
  // PREVIOUS_TAG is for the tests; CI reads the tags.
  assert.doesNotMatch(plan.env, /PREVIOUS_TAG/);
  // The step runs it directly, so it must be executable.
  const mode = statSync(new URL('../ci/plan-version.sh', import.meta.url)).mode;
  assert.ok(mode & 0o100, 'scripts/ci/plan-version.sh is not executable');
});

test('a release is signed by scripts/ci/sign-release.sh, which every app build rehearses, and by nothing else', () => {
  const jobs = jobSteps(workflow);
  const release = jobs.get('sign').find((step) => step.name === 'Sign and package the release');
  assert.match(release.run, /^scripts\/ci\/sign-release\.sh "\$RUNNER_TEMP\/unsigned" "\$RUNNER_TEMP\/release"$/m);
  // The secrets come in through the environment, never written into the script.
  assert.ok(!release.run.includes('${{'), release.run);
  for (const line of [
    'P12: ${{ secrets.MMC_SIGNING_IDENTITY_P12 }}',
    'MMC_P12_PASSWORD: ${{ secrets.MMC_SIGNING_IDENTITY_PASSWORD }}',
    'UPDATE_KEY: ${{ secrets.MMC_UPDATE_KEY }}',
    'PUBLIC_KEY: ${{ vars.MMC_UPDATE_PUBLIC_KEY }}',
    'VERSION: ${{ needs.version.outputs.version }}',
  ]) {
    assert.ok(release.env.split('\n').includes(line), `the release's signing step lacks ${line}`);
  }
  // The rehearsal runs the same script on every run of the macOS job, before a release needs it, and cannot hang the
  // job. A condition would leave it out of some runs, and continue-on-error would let it fail unseen.
  const rehearsal = jobs.get('macos').find((step) => step.name === 'Rehearse a release with a throwaway identity');
  assert.match(rehearsal.run, /\bscripts\/ci\/sign-release\.sh "\$work\/unsigned"/);
  assert.match(rehearsal.run, /^archive="\$\(sign_release /m, 'the rehearsal never signs a release');
  assert.equal(rehearsal.if, undefined, 'the rehearsal runs only on some runs');
  assert.equal(rehearsal['continue-on-error'], undefined, 'the rehearsal may fail without failing the job');
  assert.ok(!rehearsal.run.includes('${{'), rehearsal.run);
  assert.ok(rehearsal['timeout-minutes'], 'the rehearsal has no time limit');
  // A step that signed the app with an identity, or packaged it, would rehearse something other than what a release
  // runs. scripts/sign-app.sh, which build-app.sh runs, signs with an identity whenever MMC_SIGNING_IDENTITY is in its
  // environment: no step, job or workflow sets it.
  for (const [job, steps] of jobs) {
    for (const step of steps) {
      assert.doesNotMatch(step.run ?? '', /scripts\/(sign-app|package-release)\.sh|\bMMC_SIGNING_IDENTITY=/,
        `${job}: ${step.name ?? step.run}`);
      assert.doesNotMatch(step.run ?? '', /\bcodesign\b[^\n]*\s(--sign|-s)\s+(?!-(\s|$))/m,
        `${job}: ${step.name ?? step.run} signs with codesign`);
    }
  }
  assert.doesNotMatch(workflow, /^\s*MMC_SIGNING_(IDENTITY|KEYCHAIN)\s*:/m, 'the workflow sets a signing identity');
  // The steps run it directly, so it must be executable.
  const mode = statSync(new URL('../ci/sign-release.sh', import.meta.url)).mode;
  assert.ok(mode & 0o100, 'scripts/ci/sign-release.sh is not executable');
});

test('a release without its secrets fails on Linux, and only the signing step gets their values', () => {
  const blocks = jobBlocks(workflow);
  const steps = jobSteps(workflow);
  // The check needs the version alone, so it runs beside the tests, and on Linux, so a release without its secrets
  // never waits for a macOS runner to find out.
  const check = blocks.get('release-secrets');
  assert.ok(check, 'no job checks the release secrets');
  assert.deepEqual(needsOf(check), ['version']);
  assert.equal(jobKey(check, 'if'), "needs.version.outputs.release == 'true'");
  assert.match(jobKey(check, 'runs-on'), /^ubuntu-/);
  // It records no deployment: signing is the release's, and a release whose tests then fail deployed nothing.
  assert.match(jobKey(check, 'environment'), /^deployment: false$/m);
  // Signing waits for it, and a status function in its condition would let it sign after a failed check.
  const sign = blocks.get('sign');
  assert.ok(needsOf(sign).includes('release-secrets'), '"Sign the release" does not wait for the check');
  assert.equal(jobKey(sign, 'if'), "needs.version.outputs.release == 'true'");
  // The secrets are kept in the release environment, which only these two jobs are in.
  const inRelease = [...blocks].filter(([, block]) => environmentOf(block) === 'release').map(([name]) => name);
  assert.deepEqual(inRelease.sort(), ['release-secrets', 'sign']);
  // The check's runner receives the secrets' values, which its step turns into whether each is set: the job runs
  // one inline script, no checkout and no action, whose code would run beside them.
  const [only, ...others] = steps.get('release-secrets');
  assert.deepEqual(others, [], 'the check runs more than one step');
  assert.equal(only.uses, undefined, 'the check runs an action');
  // Anywhere in the workflow, a secret is read in one of two places only: whether it is set, in the check, and its
  // value, in the step that signs. Comment lines are left out.
  const signing = steps.get('sign').find((step) => step.name === 'Sign and package the release');
  const reads = { 'release-secrets': [], sign: [], elsewhere: [] };
  const header = workflow.slice(0, workflow.indexOf('\njobs:'));
  for (const [where, text] of [['elsewhere', header], ...blocks]) {
    const code = text.split('\n').filter((line) => !/^\s*#/.test(line)).join('\n');
    for (const [expression, inside] of code.matchAll(/\$\{\{([\s\S]*?)\}\}/g)) {
      if (!/\bsecrets\b/.test(inside) || /^\s*secrets\.GITHUB_TOKEN\s*$/.test(inside)) continue;
      (reads[where] ?? reads.elsewhere).push(expression);
    }
  }
  assert.deepEqual(reads.elsewhere, [], 'a job other than the check and the signing reads a secret');
  for (const secret of ['MMC_SIGNING_IDENTITY_P12', 'MMC_SIGNING_IDENTITY_PASSWORD', 'MMC_UPDATE_KEY']) {
    const set = `\${{ secrets.${secret} != '' }}`;
    assert.ok(reads['release-secrets'].includes(set), `the check does not look for ${secret}`);
    assert.ok(signing.env.includes(`\${{ secrets.${secret} }}`), `the signing step does not get ${secret}`);
  }
  for (const read of reads['release-secrets']) {
    assert.match(read, /^\$\{\{ secrets\.\w+ != '' \}\}$/, `the check gets a value: ${read}`);
  }
  for (const read of reads.sign) {
    assert.ok(signing.env.split('\n').some((line) => line.endsWith(`: ${read}`)),
      `"Sign the release" reads ${read} outside its signing step`);
  }
  assert.match(only.env, /^PUBLIC_KEY: \$\{\{ vars\.MMC_UPDATE_PUBLIC_KEY \}\}$/m);
  // The check fails, naming every one that is missing, and passes when all four are there.
  const run = (env) => spawnSync('bash', ['-eo', 'pipefail', '-c', only.run], {
    encoding: 'utf8',
    env: { PATH: process.env.PATH, ...env },
  });
  const missing = run({ HAS_P12: 'false', HAS_P12_PASSWORD: 'true', HAS_UPDATE_KEY: 'false', PUBLIC_KEY: '' });
  assert.equal(missing.status, 1, missing.stdout + missing.stderr);
  for (const name of ['MMC_SIGNING_IDENTITY_P12', 'MMC_UPDATE_KEY', 'MMC_UPDATE_PUBLIC_KEY']) {
    assert.match(missing.stdout, new RegExp(`::error::.*\\b${name}\\b`), `the check does not name ${name}`);
  }
  assert.doesNotMatch(missing.stdout, /MMC_SIGNING_IDENTITY_PASSWORD/, 'the check names a secret that is there');
  const there = run({ HAS_P12: 'true', HAS_P12_PASSWORD: 'true', HAS_UPDATE_KEY: 'true', PUBLIC_KEY: 'key' });
  assert.equal(there.status, 0, there.stdout + there.stderr);
});
