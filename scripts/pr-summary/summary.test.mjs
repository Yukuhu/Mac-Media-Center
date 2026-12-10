import assert from "node:assert/strict";
import { copyFile, mkdir, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import { CHECKS, MARKER, buildModel, collectSuite, main, parseJUnit, render } from "./summary.mjs";

const fixtures = fileURLToPath(new URL("./fixtures/", import.meta.url));
const fixture = (name) => readFile(path.join(fixtures, name), "utf8");

// ---- parseJUnit: what Swift Testing, node --test and Playwright write

test("reads Swift Testing's results: failures by their message, skipped tests, empty suites", async () => {
    const result = parseJUnit(await fixture("swift-failed.xml"));
    assert.deepEqual([result.passed, result.failed, result.skipped], [1, 2, 1]);
    assert.deepEqual(result.failures.map((entry) => entry.name),
        ["linksOnTheServerOpenInTheJellyfinSurface()", "jellyfinWebIsUnderTheServersBaseURL(url:start:)"]);
    const [, second] = result.failures;
    assert.equal(second.className, "MMCHomeTests.JellyfinWebTests");
    assert.equal(second.message,
        'Expectation failed: start == "http://jf.local:8096/web/" (error): the base <url> & its path');
    assert.equal(second.trace, "");
    assert.deepEqual(parseJUnit(await fixture("swift-passed.xml")),
        { passed: 3, failed: 0, skipped: 0, failures: [] });
});

test("reads node --test's results, whose testcases sit right under testsuites", async () => {
    const result = parseJUnit(await fixture("node-failed.xml"));
    assert.deepEqual([result.passed, result.failed, result.skipped], [1, 1, 1]);
    assert.equal(result.failures[0].name, "the services with a choice are read tolerantly");
    assert.match(result.failures[0].message, /^Expected values to be strictly deep-equal/);
    assert.match(result.failures[0].trace, /model\.test\.mjs:4:42/);
});

test("reads testcases in nested suites, as describe blocks write them, and beside them", async () => {
    assert.deepEqual(parseJUnit(await fixture("node-nested.xml")), { passed: 3, failed: 0, skipped: 0, failures: [] });
});

test("reads Playwright's results: the message, the report as the details, an empty skipped element", async () => {
    const result = parseJUnit(await fixture("playwright-failed.xml"));
    assert.deepEqual([result.passed, result.failed, result.skipped], [1, 1, 1]);
    const [failed] = result.failures;
    assert.equal(failed.className, "jellyfin.spec.mjs");
    assert.equal(failed.message, "expect(locator).toHaveText(expected) failed");
    assert.match(failed.trace, /Received: "Jellyfin isn’t set up yet\. Press OK to see how\."/);
    assert.doesNotMatch(failed.trace, /ATTACHMENT/);
});

test("a failure with only a body uses its first line as the message; one with neither says so", () => {
    const body = '<testsuites><testsuite><testcase name="a()" classname="x.Y"><failure>first\nsecond</failure>'
        + "</testcase></testsuite></testsuites>";
    assert.equal(parseJUnit(body).failures[0].message, "first");
    const bare = '<testsuite><testcase name="a()" classname="x.Y"><failure/></testcase></testsuite>';
    assert.equal(parseJUnit(bare).failures[0].message, "No failure message");
    const error = '<testsuite><testcase name="a()" classname="x.Y"><error message="crashed"/></testcase></testsuite>';
    assert.equal(parseJUnit(error).failed, 1);
});

test("an empty report has no tests", () => {
    for (const xml of ["<testsuites></testsuites>", "<testsuites/>", '<testsuite name="x" tests="0"/>']) {
        assert.deepEqual(parseJUnit(xml), { passed: 0, failed: 0, skipped: 0, failures: [] }, xml);
    }
});

test("decodes numeric references in messages", () => {
    const xml = '<testsuite><testcase name="a()" classname="x.Y">'
        + '<failure message="first&#10;second&#x9;tabbed"/></testcase></testsuite>';
    assert.equal(parseJUnit(xml).failures[0].message, "first\nsecond\ttabbed");
});

test("reads a report with thousands of tests and megabytes of captured output", () => {
    const cases = Array.from({ length: 3000 },
        (_, index) => `<testcase name="t${index}() &lt;&amp;&gt;" classname="x.Y"/>`);
    const xml = `<testsuites><testsuite>${cases.join("")}<system-out><![CDATA[${"log <line> & more\n".repeat(200000)}`
        + "]]></system-out></testsuite></testsuites>";
    assert.equal(parseJUnit(xml).passed, 3000);
});

test("rejects malformed XML and documents that are not JUnit results", async () => {
    assert.throws(() => parseJUnit(""), /Malformed JUnit XML/);
    assert.throws(() => parseJUnit("<html></html>"), /Malformed JUnit XML/);
    assert.throws(() => parseJUnit("not xml"), /Malformed JUnit XML/);
    await assert.rejects(async () => parseJUnit(await fixture("truncated.xml")), /Malformed JUnit XML/);
});

// ---- collectSuite

async function folder(t, ...names) {
    const root = await mkdtemp(path.join(tmpdir(), "mmc-summary-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    await mkdir(path.join(root, "nested"));
    for (const [index, name] of names.entries()) {
        // Every report, wherever it lies below the folder.
        await copyFile(path.join(fixtures, name), path.join(root, index % 2 ? "nested" : "", name));
    }
    return root;
}

test("sums every report below a folder", async (t) => {
    const result = await collectSuite(await folder(t, "swift-passed.xml", "swift-failed.xml"));
    assert.deepEqual({ ...result, failures: result.failures.length },
        { found: true, unreadable: 0, passed: 4, failed: 2, skipped: 1, failures: 2 });
});

test("a truncated report is counted as unreadable, and the others still count", async (t) => {
    const result = await collectSuite(await folder(t, "truncated.xml", "swift-passed.xml"));
    assert.deepEqual([result.found, result.unreadable, result.passed], [true, 1, 3]);
});

test("a missing folder, or none, means the suite has no results", async (t) => {
    const root = await mkdtemp(path.join(tmpdir(), "mmc-summary-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    for (const directory of [path.join(root, "missing"), root, undefined]) {
        assert.deepEqual(await collectSuite(directory),
            { found: false, unreadable: 0, passed: 0, failed: 0, skipped: 0, failures: [] });
    }
});

// ---- render

const NO_SUITE = { found: false, unreadable: 0, passed: 0, failed: 0, skipped: 0, failures: [] };
const PASSED = { found: true, unreadable: 0, passed: 12, failed: 0, skipped: 1, failures: [] };

function model({ results = {}, suites = {}, version, codeChanged = "true", jobs = [], attempt = "1" } = {}) {
    const needs = Object.fromEntries(
        CHECKS.map(({ key }) => [key, { result: results[key] ?? "success", outputs: {} }]));
    if (version) needs.version = version;
    const allSuites = Object.fromEntries(CHECKS.filter((check) => check.suite)
        .map(({ suite }) => [suite, suites[suite] ?? PASSED]));
    return buildModel({
        env: {
            NEEDS_JSON: JSON.stringify(needs),
            JOBS_JSON: JSON.stringify(jobs),
            HEAD_SHA: "0123456789abcdef",
            RUN_URL: "https://github.com/example/run/1",
            RUN_NUMBER: "42",
            RUN_ATTEMPT: attempt,
            RUN_STARTED_AT: "2026-12-10T12:00:00Z",
            CODE_CHANGED: codeChanged,
        },
        suites: allSuites,
        now: Date.parse("2026-12-10T12:07:05Z"),
    });
}

test("a run where every job passed says so, with a row per job", () => {
    const comment = render(model());
    assert.ok(comment.startsWith(`${MARKER}\n## ✅ CI passed\n`));
    assert.match(comment, /` 0123456 ` · \[run #42\]\(https:\/\/github\.com\/example\/run\/1\) · 7m 5s/);
    for (const { label } of CHECKS) assert.match(comment, new RegExp(`\\| ${label.replace(/[()]/g, "\\$&")} \\| ✅`));
    assert.match(comment, /\| Swift tests \(Linux\) \| ✅ 12 passed, 1 skipped \|/);
    assert.doesNotMatch(comment, /Failed tests/);
});

test("a failed test fails the run and is listed with its message and details", async () => {
    const report = parseJUnit(await fixture("playwright-failed.xml"));
    const suites = { "e2e-webkit": { found: true, unreadable: 0, ...report } };
    const comment = render(model({ results: { "e2e-webkit": "failure" }, suites }));
    assert.match(comment, /## ❌ CI failed/);
    assert.match(comment, /\| Browser tests \(WebKit\) \| ❌ 1 failed, 1 passed, 1 skipped \|/);
    assert.match(comment, /### Failed tests\n\n#### Browser tests \(WebKit\)/);
    assert.match(comment, /\*\*` jellyfin\.spec\.mjs `\*\* › ` once Home Control names its server/);
    assert.match(comment, /```text\nexpect\(locator\)\.toHaveText\(expected\) failed\n```/);
    assert.match(comment, /<details><summary>Details<\/summary>/);
});

test("a Swift failure shows its message and no empty details", async () => {
    const suites = { linux: { found: true, unreadable: 0, ...parseJUnit(await fixture("swift-failed.xml")) } };
    const comment = render(model({ results: { linux: "failure" }, suites }));
    assert.match(comment, /\*\*` JellyfinWebTests `\*\* › ` jellyfinWebIsUnderTheServersBaseURL\(url:start:\) `/);
    assert.doesNotMatch(comment, /<details>/);
});

test("a job that failed before its tests, or after them, points to its log", () => {
    const jobs = [
        { name: "Build and test on macOS", html_url: "https://github.com/example/job/7", conclusion: "failure" },
        { name: "Build and test on Linux", html_url: "https://github.com/example/job/8", conclusion: "failure" },
    ];
    const comment = render(model({
        results: { macos: "failure", linux: "failure", app: "failure" },
        suites: { macos: NO_SUITE, linux: PASSED },
        jobs,
    }));
    assert.match(comment,
        /\| Swift tests \(macOS\) \| ❌ failed before tests ran · \[job log\]\(https:\/\/github\.com\/example\/job\/7\) \|/);
    assert.match(comment, /\| Swift tests \(Linux\) \| ❌ 12 passed, 1 skipped, but the job failed · \[job log\]/);
    assert.match(comment, /\| App and release rehearsal \| ❌ job log \|/);
});

test("a cancelled job fails the run, and a job never reached reads as not run", () => {
    const comment = render(model({ results: { "e2e-chromium": "cancelled", dependencies: "skipped" } }));
    assert.match(comment, /## ❌ CI failed/);
    assert.match(comment, /\| Browser tests \(Chromium\) \| ❌ cancelled · job log \|/);
    assert.match(comment, /\| Dependency review \| ⏭️ not run \|/);
});

test("of a job that ran several times, the log of a failed run is linked", () => {
    const jobs = [
        { name: "Scan the code (actions)", html_url: "https://github.com/example/job/1", conclusion: "success" },
        { name: "Scan the code (javascript-typescript)", html_url: "https://github.com/example/job/2",
            conclusion: "failure" },
    ];
    const comment = render(model({ results: { codeql: "failure" }, jobs }));
    assert.match(comment, /\| Code scan \(CodeQL\) \| ❌ \[job log\]\(https:\/\/github\.com\/example\/job\/2\) \|/);
});

test("documentation alone: the skipped jobs are left out on purpose, and the run passes", () => {
    const skipped = Object.fromEntries(
        CHECKS.filter(({ key }) => key !== "commits").map(({ key }) => [key, "skipped"]));
    const comment = render(model({ results: skipped, codeChanged: "false" }));
    assert.match(comment, /## ✅ CI passed/);
    assert.match(comment, /Only documentation changed, so nothing was built or tested\./);
});

test("says which version merging releases, or that it releases nothing", () => {
    const releases = render(model({
        version: { result: "success", outputs: { releasable: "true", version: "0.2.0", previous: "v0.1.0" } },
    }));
    assert.match(releases, /Merging this releases \*\*v0\.2\.0\*\* \(now v0\.1\.0\)\./);
    const first = render(model({ version: { result: "success", outputs: { releasable: "true", version: "0.1.0" } } }));
    assert.match(first, /Merging this releases \*\*v0\.1\.0\*\* \(the first release\)\./);
    const nothing = render(model({
        version: { result: "success", outputs: { releasable: "false", version: "0.1.0", previous: "v0.1.0" } },
    }));
    assert.match(nothing, /Merging this releases nothing/);
    // A version that is not three numbers is never shown: it comes from commit messages.
    const odd = render(model({ version: { result: "success", outputs: { releasable: "true", version: "1.0.0 @x" } } }));
    assert.doesNotMatch(odd, /Merging this/);
    assert.doesNotMatch(render(model({ version: { result: "failure", outputs: {} } })), /Merging this/);
});

test("names a later attempt of the run", () => {
    assert.match(render(model({ attempt: "2" })), /\[run #42, attempt 2\]/);
});

test("untrusted text from a report is only ever shown as code", async () => {
    const suites = { linux: { found: true, unreadable: 0, ...parseJUnit(await fixture("hostile.xml")) } };
    const comment = render(model({ results: { linux: "failure" }, suites }));
    const outsideCode = comment
        .replace(/(`+)text\n[\s\S]*?\n\1/g, "")
        .replace(/(`+) [^`][\s\S]*? \1/g, "");
    for (const forbidden of ["@someone", "<script>", "</details> @", "<img", "**bold**", "[link]"]) {
        assert.ok(!outsideCode.includes(forbidden), forbidden);
    }
    // The fences are longer than any run of backticks inside them.
    assert.match(comment, /`````text\n/);
});

test("a long run of failures stays under GitHub's limit for a comment", () => {
    const failures = Array.from({ length: 40 }, (_, index) => ({
        className: "MMCHomeTests.HostTests",
        name: `test${index}()`,
        message: "x".repeat(2000),
        trace: Array.from({ length: 200 }, (__, line) => `line ${line} ${"y".repeat(200)}`).join("\n"),
    }));
    const suites = { linux: { found: true, unreadable: 0, passed: 0, failed: 40, skipped: 0, failures } };
    const comment = render(model({ results: { linux: "failure" }, suites }));
    assert.ok(comment.length <= 60000, String(comment.length));
    assert.match(comment, /…and \d+ more · \[full run\]/);
    assert.match(comment, /x{298}…/);
});

// ---- main

test("main reads each suite's folder and writes the comment", async (t) => {
    const root = await mkdtemp(path.join(tmpdir(), "mmc-summary-"));
    t.after(() => rm(root, { recursive: true, force: true }));
    await mkdir(path.join(root, "junit", "linux"), { recursive: true });
    await mkdir(path.join(root, "junit", "home-unit"), { recursive: true });
    await copyFile(path.join(fixtures, "swift-failed.xml"),
        path.join(root, "junit", "linux", "linux-swift-testing.xml"));
    await copyFile(path.join(fixtures, "node-nested.xml"), path.join(root, "junit", "home-unit", "junit.xml"));
    const needs = Object.fromEntries(CHECKS.map(({ key }) => [key, { result: "success", outputs: {} }]));
    needs.linux.result = "failure";
    await main({
        NEEDS_JSON: JSON.stringify(needs),
        JOBS_JSON: "",
        HEAD_SHA: "abcdef0123456",
        RUN_URL: "https://github.com/example/run/2",
        RUN_NUMBER: "7",
        RUN_ATTEMPT: "",
        RUN_STARTED_AT: "",
        CODE_CHANGED: "true",
        JUNIT_DIR: path.join(root, "junit"),
        SUMMARY_FILE: path.join(root, "summary.md"),
    });
    const comment = await readFile(path.join(root, "summary.md"), "utf8");
    assert.match(comment, /\| Swift tests \(Linux\) \| ❌ 2 failed, 1 passed, 1 skipped \|/);
    assert.match(comment, /\| Home screen unit tests \| ✅ 3 passed \|/);
    // A suite whose folder is missing passed without reports.
    assert.match(comment, /\| Browser tests \(WebKit\) \| ✅ \|/);
    assert.match(comment, / · 0s\n/);
});
