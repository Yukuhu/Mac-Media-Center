// The workflow's rules that a run shows only once it needs them (docs/dev/ci-and-releases.md). The workflow is read as
// text: the job that runs these tests has no YAML parser. Run with `node --test scripts/tests/*.test.mjs`.
import assert from 'node:assert/strict';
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
