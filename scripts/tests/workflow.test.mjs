// The workflow's rules that a run shows only once it needs them (docs/dev/ci-and-releases.md). The workflow is read as
// text: the job that runs these tests has no YAML parser. Run with `node --test scripts/tests`.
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
  // Only a push to main releases.
  assert.match(plan.env, /^ON_MAIN: \$\{\{ github\.event_name == 'push' && github\.ref == 'refs\/heads\/main' \}\}$/m);
  // PREVIOUS_TAG is for the tests; CI reads the tags.
  assert.doesNotMatch(plan.env, /PREVIOUS_TAG/);
  // The step runs it directly, so it must be executable.
  const mode = statSync(new URL('../ci/plan-version.sh', import.meta.url)).mode;
  assert.ok(mode & 0o100, 'scripts/ci/plan-version.sh is not executable');
});
