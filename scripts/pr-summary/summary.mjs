// Writes the comment CI leaves on a pull request: one row per job, the failed tests with their messages, and the
// version that merging would release (docs/dev/ci-and-releases.md). Ported from Home Control's summary, without its
// SonarCloud and dependency checksum parts, and reading the JUnit results that Swift Testing, `node --test` and
// Playwright write.
import { readdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { XMLParser, XMLValidator } from "fast-xml-parser";

export const MARKER = "<!-- mac-media-center-ci-summary -->";

const MAX_COMMENT = 60000;
const MAX_FAILURES = 10;
const MAX_MESSAGE = 300;
const MAX_TRACE_LINES = 30;
const REPORT_READ_BATCH_SIZE = 4;

// The row order of the comment. `job` is the job's display name in ci.yml, which is how the GitHub API identifies it;
// `suite` names the folder of JUnit results that belong to the job. A job that runs several times is named
// "<job> (<language>)" there.
export const CHECKS = [
    { key: "commits", job: "Check commit messages", label: "Commit messages" },
    { key: "version", job: "Work out the version", label: "Version" },
    { key: "linux", job: "Build and test on Linux", label: "Swift tests (Linux)", suite: "linux" },
    { key: "macos", job: "Build and test on macOS", label: "Swift tests (macOS)", suite: "macos" },
    { key: "app", job: "Build the app", label: "App and release rehearsal" },
    { key: "mmc-sim", job: "Build mmc-sim", label: "mmc-sim" },
    { key: "home-unit", job: "Home screen unit tests", label: "Home screen unit tests", suite: "home-unit" },
    { key: "e2e-webkit", job: "Browser tests (WebKit)", label: "Browser tests (WebKit)", suite: "e2e-webkit" },
    { key: "e2e-chromium", job: "Browser tests (Chromium)", label: "Browser tests (Chromium)", suite: "e2e-chromium" },
    { key: "jellyfin", job: "Jellyfin sign-in", label: "Jellyfin sign-in (real server)", suite: "jellyfin" },
    { key: "scripts", job: "Test the CI scripts", label: "CI scripts", suite: "scripts" },
    { key: "dependencies", job: "Dependency review", label: "Dependency review" },
    { key: "codeql", job: "Scan the code", label: "Code scan (CodeQL)" },
];

const parser = new XMLParser({
    ignoreAttributes: false,
    attributeNamePrefix: "@",
    parseTagValue: false,
    isArray: (name) => name === "testsuite" || name === "testcase",
    // Line breaks in messages can come as numeric references such as &#10;.
    htmlEntities: true,
    // Captured output can run to megabytes and is never shown.
    updateTag: (name) => (name === "system-out" || name === "system-err" || name === "properties" ? false : name),
});

/** Every testcase of a results document, however its tool nests them: `node --test` puts them right under
 * `testsuites`, and `describe` blocks in nested `testsuite` elements. */
function testcases(element) {
    if (element === null || typeof element !== "object") return [];
    return [...(element.testcase ?? []), ...(element.testsuite ?? []).flatMap(testcases)];
}

export function parseJUnit(xml) {
    const valid = XMLValidator.validate(xml);
    if (valid !== true) throw new Error(`Malformed JUnit XML: ${valid.err.msg}`);
    const document = parser.parse(xml);
    const root = document.testsuites ?? (document.testsuite ? { testsuite: document.testsuite } : undefined);
    if (root === undefined) throw new Error("Malformed JUnit XML: no testsuites or testsuite element");
    const result = { passed: 0, failed: 0, skipped: 0, failures: [] };
    for (const testcase of testcases(root === "" ? {} : root)) {
        const problem = [testcase.failure, testcase.error].flat().find((entry) => entry !== undefined);
        if (problem !== undefined) {
            result.failed++;
            result.failures.push(failure(testcase, problem));
        } else if (testcase.skipped !== undefined) {
            result.skipped++;
        } else {
            result.passed++;
        }
    }
    return result;
}

function failure(testcase, problem) {
    const trace = String(typeof problem === "string" ? problem : problem["#text"] ?? "").trim();
    const stated = typeof problem === "string" ? "" : String(problem["@message"] ?? "").trim();
    const message = stated || trace.split("\n")[0] || "No failure message";
    return { className: String(testcase["@classname"] ?? ""), name: String(testcase["@name"] ?? ""), message, trace };
}

export async function collectSuite(directory) {
    const result = { found: false, unreadable: 0, passed: 0, failed: 0, skipped: 0, failures: [] };
    if (!directory) return result;
    let names;
    try {
        names = (await readdir(directory, { recursive: true })).filter((name) => /\.xml$/.test(name)).sort();
    } catch (error) {
        if (error.code === "ENOENT") return result;
        throw error;
    }
    result.found = names.length > 0;
    for (let index = 0; index < names.length; index += REPORT_READ_BATCH_SIZE) {
        const batch = names.slice(index, index + REPORT_READ_BATCH_SIZE);
        const reports = await Promise.all(batch.map(async (name) => {
            try {
                return parseJUnit(await readFile(path.join(directory, name), "utf8"));
            } catch {
                // A test process that died mid-write leaves a truncated file; the others still count.
                return null;
            }
        }));
        for (const parsed of reports) {
            if (parsed === null) {
                result.unreadable++;
                continue;
            }
            result.passed += parsed.passed;
            result.failed += parsed.failed;
            result.skipped += parsed.skipped;
            result.failures.push(...parsed.failures);
        }
    }
    return result;
}

// Untrusted text is only ever rendered as code, where it cannot produce markup or mentions.
function code(text) {
    const flat = String(text).replace(/\s+/g, " ").trim() || " ";
    const ticks = "`".repeat(longestRun(flat) + 1);
    return `${ticks} ${flat} ${ticks}`;
}

function block(text) {
    const ticks = "`".repeat(Math.max(3, longestRun(text) + 1));
    return `${ticks}text\n${text}\n${ticks}`;
}

function longestRun(text) {
    return Math.max(0, ...(String(text).match(/`+/g) ?? []).map((run) => run.length));
}

function shorten(text, limit) {
    return text.length > limit ? `${text.slice(0, limit - 1)}…` : text;
}

function counts(suite) {
    const parts = [];
    if (suite.failed > 0) parts.push(`${suite.failed} failed`);
    parts.push(`${suite.passed} passed`);
    if (suite.skipped > 0) parts.push(`${suite.skipped} skipped`);
    if (suite.unreadable > 0) {
        parts.push(`${suite.unreadable} result ${suite.unreadable === 1 ? "file" : "files"} unreadable`);
    }
    return parts.join(", ");
}

function link(text, url) {
    return url ? `[${text}](${url})` : text;
}

function suiteRow(check) {
    const { result, suite, logUrl } = check;
    const log = link("job log", logUrl);
    if (result === "success") return suite.found ? `✅ ${counts(suite)}` : "✅";
    if (result !== "failure") return "⏭️ not run";
    if (!suite.found) return `❌ failed before tests ran · ${log}`;
    if (suite.failed > 0) return `❌ ${counts(suite)}`;
    return `❌ ${counts(suite)}, but the job failed · ${log}`;
}

function row(check) {
    // A job cancelled or timed out while the run continued must still surface as a failure; only `skipped` (the run
    // never reached it) reads as "not run".
    if (check.result === "cancelled") return `❌ cancelled · ${link("job log", check.logUrl)}`;
    if (check.suite) return suiteRow(check);
    if (check.result === "success") return "✅";
    if (check.result === "failure") return `❌ ${link("job log", check.logUrl)}`;
    return "⏭️ not run";
}

/** What merging would release, from the version job's outputs; nothing when that job did not say. */
function release(version) {
    if (version?.result !== "success") return [];
    const { releasable, version: next, previous } = version.outputs ?? {};
    // Only a version of three numbers is shown: the outputs come from commit messages.
    if (!/^\d+\.\d+\.\d+$/.test(String(next ?? ""))) return [];
    const since = /^v\d+\.\d+\.\d+$/.test(String(previous ?? "")) ? ` (now ${previous})` : " (the first release)";
    return releasable === "true"
        ? ["", `Merging this releases **v${next}**${since}.`]
        : ["", "Merging this releases nothing: no `feat` or `fix` commits since the last release."];
}

function failedTest({ className, name, message, trace }, traces) {
    // Swift Testing writes Module.Type, Playwright the spec's file name, which stays whole.
    const where = /\.m?[jt]s$/.test(className) ? className : className.split(".").pop();
    const lines = [`**${code(where || "test")}** › ${code(name)}`, "", block(shorten(message, MAX_MESSAGE))];
    if (traces && trace && trace !== message) {
        const all = trace.split("\n");
        const shown = all.slice(0, MAX_TRACE_LINES);
        if (all.length > shown.length) shown.push(`… ${all.length - shown.length} more lines`);
        lines.push("", "<details><summary>Details</summary>", "", block(shown.join("\n")), "", "</details>");
    }
    return lines.join("\n");
}

function duration(seconds) {
    const whole = Math.max(0, Math.round(seconds));
    return whole < 60 ? `${whole}s` : `${Math.floor(whole / 60)}m ${whole % 60}s`;
}

function failedTests(model, { traces, limit }) {
    const groups = model.checks.filter((check) => check.suite?.failures.length > 0);
    if (groups.length === 0) return [];
    const lines = ["", "### Failed tests"];
    for (const check of groups) {
        lines.push("", `#### ${check.label}`);
        const entries = check.suite.failures;
        for (const entry of entries.slice(0, limit)) lines.push("", failedTest(entry, traces));
        if (entries.length > limit) {
            lines.push("", `…and ${entries.length - limit} more · ${link("full run", model.runUrl)}`);
        }
    }
    return lines;
}

function compose(model, options) {
    // Only when nothing but documentation changed are checks left out on purpose.
    const passed = model.checks.every((check) => check.result === "success"
        || (model.documentationOnly && check.result === "skipped" && check.key !== "commits"));
    const attempt = model.runAttempt > 1 ? `, attempt ${model.runAttempt}` : "";
    const run = `run #${model.runNumber}${attempt}`;
    const lines = [
        MARKER,
        passed ? "## ✅ CI passed" : "## ❌ CI failed",
        `${code(model.headSha.slice(0, 7))} · ${link(run, model.runUrl)} · ${duration(model.durationSeconds)}`,
        ...(model.documentationOnly ? ["", "Only documentation changed, so nothing was built or tested."] : []),
        ...release(model.version),
        "",
        "| Check | Result |",
        "|---|---|",
        ...model.checks.map((check) => `| ${check.label} | ${row(check)} |`),
        ...failedTests(model, options),
    ];
    return `${lines.join("\n")}\n`;
}

export function render(model) {
    let options = { traces: true, limit: MAX_FAILURES };
    let comment = compose(model, options);
    if (comment.length > MAX_COMMENT) {
        options = { ...options, traces: false };
        comment = compose(model, options);
    }
    while (comment.length > MAX_COMMENT && options.limit > 0) {
        options = { ...options, limit: options.limit - 1 };
        comment = compose(model, options);
    }
    return comment;
}

// Of a job that ran several times, the log worth opening is that of a run that failed.
function logUrl(jobs, job) {
    const runs = jobs.filter((entry) => entry.name === job || entry.name.startsWith(`${job} (`));
    return (runs.find((entry) => entry.conclusion === "failure") ?? runs[0])?.html_url;
}

export function buildModel({ env, suites, now }) {
    const needs = JSON.parse(env.NEEDS_JSON);
    const jobs = JSON.parse(env.JOBS_JSON || "[]");
    const started = Date.parse(env.RUN_STARTED_AT);
    return {
        headSha: env.HEAD_SHA,
        runUrl: env.RUN_URL,
        runNumber: Number(env.RUN_NUMBER),
        runAttempt: Number(env.RUN_ATTEMPT || 1),
        documentationOnly: env.CODE_CHANGED === "false",
        durationSeconds: Number.isNaN(started) ? 0 : (now - started) / 1000,
        version: needs.version,
        checks: CHECKS.map(({ key, job, label, suite }) => ({
            key,
            label,
            result: needs[key]?.result ?? "skipped",
            logUrl: logUrl(jobs, job),
            ...(suite ? { suite: suites[suite] } : {}),
        })),
    };
}

/** Reads the results under `JUNIT_DIR`, one folder per suite, and writes the comment to `SUMMARY_FILE`. */
export async function main(env) {
    const suites = {};
    for (const { suite } of CHECKS.filter((check) => check.suite)) {
        suites[suite] = await collectSuite(env.JUNIT_DIR && path.join(env.JUNIT_DIR, suite));
    }
    await writeFile(env.SUMMARY_FILE, render(buildModel({ env, suites, now: Date.now() })));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
    await main(process.env);
}
