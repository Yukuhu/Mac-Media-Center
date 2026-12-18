# CI and releases: one gate for pull requests, a signed release after every releasable push to main

**Status:** built in the same draft pull request, for the owner to review. Builds on
[updates and signing](2026-12-09-updates-and-signing-design.md), whose manual `scripts/release.sh` this replaces.
Modelled on Home Control's CI (`.github/workflows/ci.yml` and `docs/dev/ci-and-releases.md` there). Everything marked
**[designer's call]** may still be changed.

## Why now

The owner asked for the CI to be overhauled and made faster, along the lines of Home Control's, and for a release to
come out of the builds here. Today:

- three jobs (`linux`, `macos`, `home-ui`) run on every pull request, documentation-only ones included;
- every job compiles the whole package and its dependencies from scratch;
- the macOS job builds and tests, then builds the app and rehearses a signed release, one step after the other;
- the browser tests run in WebKit only, and build mmc-sim themselves;
- nothing checks commit messages, scans the code or reviews new dependencies;
- a release is made by hand on the owner's Mac (`scripts/release.sh`), with a version raised by hand in `MacApp.swift`.

## Settled by the owner

| Question | Answer |
|---|---|
| How does CI release? | **CI signs and publishes.** The signing identity and the update key become secrets. Every push to `main` with releasable commits publishes a signed release, which installed Macs take while the TV is off. Until the secrets exist, a release fails with instructions. |
| A SonarCloud quality gate? | **Not yet.** CodeQL and the tests gate pull requests. |
| A summary comment on pull requests? | **Yes:** Home Control's summary script, ported. |

## Goals

- A pull request gets one required check, **CI passed**, that passes only if every job passed or was left out on
  purpose.
- A pull request that changes only documentation builds and tests nothing.
- No job compiles the dependencies again while `Package.resolved` and the toolchain stay the same.
- WebKit and Chromium each get a job, against one mmc-sim built for both.
- Every commit of a pull request follows Conventional Commits, from which the version and the release notes are made.
- A push to `main` with `feat` or `fix` commits publishes `v<version>`, signed with the identity and the update key,
  from a commit every test passed on.
- The secrets are seen only by the one job that signs, only on `main`. *A check on Linux now runs before it, whose
  runner receives them too; its one step learns only whether each is set, and it runs no other code. Only the signing
  step gets their values* **[owner, 2026-12-17]**.

## Jobs [designer's call]

The display names are what the summary and the job list show.

| Job | Runs on | What it does |
|---|---|---|
| Find out what changed | Linux | `scripts/code-changed.sh` decides whether a pull request changes anything besides documentation. A push to `main` always runs everything. |
| Check commit messages | Linux | Pull requests only: `scripts/check-commits.sh` on every commit. |
| Work out the version | Linux | The next version from the commits since the last tag. On a pull request it says what merging would release; on `main` it decides whether to release, and writes the notes. |
| Build and test on Linux | Linux | `swift build --build-tests`, then `swift test`, with JUnit results. |
| Build mmc-sim | Linux | One debug mmc-sim with its resources, for both browser jobs. |
| Home screen unit tests | Linux | `node --test` on the page's modules, with JUnit results. |
| Browser tests (WebKit), Browser tests (Chromium) | Linux | Playwright in one browser each, against the mmc-sim of this run. |
| Build and test on macOS | macOS | The package with the Mac app's code, and its tests; on a crash, the crash report and a run one test at a time. Never after a failed build, when the test binary would be the build cache's, an older commit's **[owner, 2026-12-12]**. |
| Build the app | macOS | The app bundle at this run's version, the Jellyfin checks, and the release rehearsal: the release's own signing script, `scripts/ci/sign-release.sh`, with a throwaway identity and update key. On a release, uploads the app for signing. *Since folded into "Build and test on macOS", after its tests, so that a run needs one macOS runner: GitHub's macOS runners can be scarce, and the app's own job sometimes never got one.* |
| Test the CI scripts | Linux | shellcheck on `scripts/`, and the tests of `check-commits.sh`, `code-changed.sh`, `plan-version.sh`, the summary script, and the workflow's steps for a failed test run, for the version and for signing. |
| Dependency review | Linux | Pull requests only: fails on a vulnerable dependency the pull request adds or changes (Swift packages and npm). |
| Scan the code (actions), (javascript-typescript) | Linux | CodeQL on the workflow and the JavaScript; a finding shows on the pull request, a scan that cannot run fails. |
| Summarise the run on the pull request | Linux | One comment per pull request, replaced on every run. |
| CI passed | Linux | The one required check. |
| Check the release secrets | Linux | *Added later:* on a release only, in the `release` environment, as soon as the version is known: fails, saying which are missing, unless the secrets and the public key are there. "Sign the release" waits for it. The check ran in that job, on macOS, so a release without its secrets waited for a macOS runner, which can be scarce, only to fail; one run's never came. It uses the environment without recording a deployment **[owner, 2026-12-17]**. |
| Sign the release | macOS | On a release only, in the `release` environment: signs the tested app with the identity, archives it, signs the archive with the update key, and checks both. |
| Release | Linux | Tags the commit, publishes the archive, its signature and the notes as the GitHub release, and attests where the archive was built. It builds nothing. |
| Compare the protocol fixtures with Home Control's main | Linux | *Added later, in a workflow of its own, `home-control.yml` ("Check against Home Control"), so never a check of a pull request nor in CI passed's needs:* every Monday and by hand, a sparse checkout of Home Control's `main`, only its copy of the fixtures, compared with `scripts/check-fixtures.sh`. Against `main`, not Home Control's releases: this repository owns the fixtures, Home Control copies a change after it is made here, and an older release lacks newer fixtures by design. A failed run is the signal; nothing opens an issue. GitHub turns a scheduled workflow off after 60 days without activity in a public repository. The end-to-end run against a Home Control build stays local, as [CI and server hardening](2026-12-08-ci-and-server-hardening-design.md) decided. |

Swift's CodeQL scan is left out for now: it needs a macOS build of its own, and CodeQL supports a Swift release some
time after it ships, so a newer Xcode would fail it. It can be added once CodeQL supports the toolchain CI uses.

## Making it faster [designer's call]

1. **Documentation only:** a pull request whose every file is documentation skips the builds, and CI passed passes.
   Documentation is `docs/`, the Markdown files at the top, the licence and the GitHub templates. The protocol fixtures
   are code: the tests read them.
2. **SwiftPM's build folder is cached** for each runner, toolchain, configuration and `Package.resolved`. A job
   restores it; only a push to `main` saves it, so pull requests never crowd the cache. The checkout gives the
   project's own sources new times, so they always build again; the dependencies, whose sources come with the cache,
   do not.
3. **mmc-sim is built once** and handed to both browser jobs, which start Playwright while the Swift tests still run.
4. **Playwright's browsers are cached** per browser and lockfile.
5. **The app is built in its own macOS job**, beside the tests, instead of after them: it is a release build, which the
   tests' debug build does not save anyway.
6. **Runs:** a newer push to a pull request cancels its run. Runs on `main` are never cancelled once started; one that
   waits is replaced by the next, whose release includes its commits. So two releases never run at once.
7. **Every job has a time limit** a few times its usual length.

## Versions [designer's call]

- **From the commits**, as in Home Control: since the last `v*` tag, a `feat` raises the minor version, a `fix`,
  `perf` or `revert` the patch; a breaking change raises the minor version while the project is below 1.0. `docs`,
  `test`, `ci`, `build`, `refactor` and `chore` release nothing. The first release, with no tag yet, is `v0.1.0`.
- **Below 1.0:** the action works out 1.0.0 for a breaking change. `scripts/ci/plan-version.sh` makes that the next
  minor version, 0.3.2 → 0.4.0, and says so in the run's summary; with no tag yet, the action gives 0.1.0 whatever
  the commits. Reaching 1.0 is a deliberate change to that script; from 1.0 on, the action's version stands. The job
  fails when the last release's tag is not major.minor.patch, or is not the version the action counted from (the
  action finds it in `git log`'s output, where a commit message can read like a tag); when the next version is not
  major.minor.patch, or not the last release's next patch, minor or major version; and when `v<version>` is a tag
  already **[owner, 2026-12-13]**.
- **Into the app:** `scripts/build-app.sh` takes the version from `MMC_VERSION`, else from the latest `v*` tag, else
  `0.0.0`. `MacApp.version` reads the bundle's `CFBundleShortVersionString`, as the updater already does, instead of
  a constant in the source that someone had to raise. mmc-sim keeps its own version: it is never released.

## Releases [designer's call]

- **When:** a push to `main` whose commits release something, once every test job, the app build and the scripts'
  tests passed.
- **Signing**, in "Sign the release" (macOS, `release` environment), checks that the secrets and the public key are
  there, and stops with what to add if not. *That check is now a Linux job of its own, "Check the release secrets",
  which signing waits for* **[owner, 2026-12-17]**. Then `scripts/ci/sign-release.sh`, with the secrets in its
  environment only:
  1. checks that the update key's public half is the repository's `MMC_UPDATE_PUBLIC_KEY`, that the app is at the
     release's version, and that it was built with that key: one built before the variable was set carries no key,
     and re-running only this job would sign it;
  2. imports the identity into a temporary keychain (`scripts/ci/import-signing-identity.sh`);
  3. signs the app built by "Build the app" (now "Build and test on macOS") with the identity (`scripts/sign-app.sh`);
  4. checks that the signature's designated requirement names the identity's certificate, by the SHA-1 the import
     printed, so that an app signed by another identity is never packaged **[owner, 2026-12-13]**;
  5. archives and signs it as `Mac-Media-Center-<version>.zip` and `.zip.sig`, and checks both signatures and,
     again, the key the app carries (`scripts/package-release.sh`);
  6. deletes the keychain and the key file, whatever happened.
- **Publishing**, in "Release" (Linux, the only job that may write to the repository): tags the tested commit
  `v<version>`, creates the release "Mac Media Center <version>" with the notes and both files, and attests the
  archive's provenance with GitHub (`gh attestation verify Mac-Media-Center-<version>.zip --repo <this repository>`).
- **The secrets**, best kept in the `release` environment with deployments limited to `main`:
  - `MMC_SIGNING_IDENTITY_P12`: the identity exported from Keychain Access as a `.p12`, in base64;
  - `MMC_SIGNING_IDENTITY_PASSWORD`: that export's passphrase;
  - `MMC_UPDATE_KEY`: the one line of `~/.config/mac-media-center/update-key`;

  and one repository variable, `MMC_UPDATE_PUBLIC_KEY`, the key's public half, which every build carries.
- **The rehearsal**, in every run that builds the app (every push to `main`, and every pull request that changes
  code), runs the release's own script, `scripts/ci/sign-release.sh`, on a throwaway set given to it as the release's
  secrets are: an identity made and exported as a `.p12`, an update key, and an app built with the key's public half
  and zipped as the release's is. It checks the archive and its signature, that another update key is refused before
  the import, whether its public half is not `PUBLIC_KEY` or the app was not built with it, and that the script left
  nothing behind **[owner, 2026-12-13]**. So the script a release runs has run before it is needed. Of its refusals,
  only those two are rehearsed: not the app's version, the certificate's SHA-1 or the identity check, which the
  rehearsal's own app, identity and signature always pass.
- `scripts/release.sh` goes: a release from a Mac would race CI's versions. `scripts/package-release.sh` still
  packages a signed app by hand, for a test.

## The summary comment [designer's call]

Home Control's `scripts/pr-summary`, without SonarCloud and the dependency checksums. It reads JUnit results:
- the Swift tests on Linux and macOS (`swift test --xunit-output`, Swift Testing's file);
- the home screen's unit tests (`node --test`'s JUnit reporter);
- WebKit and Chromium (Playwright's JUnit reporter);
- the scripts' tests.

It shows a row per job, failed tests with their messages, and the version merging would release.

## Tests

- `scripts/tests`: `check-commits.sh` and `code-changed.sh` against the subjects and file lists they must take and
  refuse; `plan-version.sh` with nothing to release, a feat, a breaking change below 1.0 and from 1.0, no tag yet, on a
  pull request and on `main`, and refusing a malformed version or last release, a last release the action did not
  count from, a next version that does not follow it, and a version that is a tag already **[owner, 2026-12-13]**; and
  the workflow, read as text: a step that runs on a failure names the earlier step it is for
  (`steps.<id>.outcome == 'failure'`), and the macOS job's crash report and run one test at a time wait on the tests,
  not on the build **[owner, 2026-12-12]**; the version step runs `plan-version.sh` with the action's outputs and
  every tag; the release and its rehearsal run `scripts/ci/sign-release.sh`, the release with its secrets in the
  environment and the rehearsal on every run of the macOS job, and no other step signs the app with an identity, or
  packages it **[owner, 2026-12-13]**. *Added later:* the weekly fixture check's workflow runs only on its schedule
  and by hand, grants no write permission, keeps no credentials from its checkouts, checks out the directory
  `scripts/check-fixtures.sh` compares, pins its actions as `ci.yml` does, and fails with the script's exit status,
  saying which failure it was.
- `scripts/pr-summary`: the summary from JUnit fixtures of every kind CI writes, passed, failed, skipped, unreadable;
  untrusted text kept as code; the comment kept under GitHub's limit.
- The workflow itself runs on this pull request; the release's signing script runs on it with the throwaway identity.
- After merging, the first push to `main` shows the release path for real: it fails with instructions until the
  secrets are added, and then, run again in full or after another push, publishes `v0.1.0`.

## For the owner, once

1. Export the identity (Keychain Access → My Certificates → "Mac Media Center Signing" → Export, `.p12`, a passphrase)
   and add the three secrets and the variable (`docs/dev/ci-and-releases.md` says how, with `gh`).
2. Make **CI passed** the one required check for `main` in the repository's rules.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| C1 | One required check, CI passed, as in Home Control |
| C2 | Documentation-only pull requests build nothing; a push to `main` builds everything |
| C3 | SwiftPM's build folder cached per toolchain, configuration and lockfile, saved only from `main` |
| C4 | One mmc-sim per run, for a WebKit and a Chromium job |
| C5 | The app built beside the macOS tests, not after them |
| C6 | Versions from Conventional Commits; below 1.0 a breaking change raises the minor version, in `scripts/ci/plan-version.sh` |
| C7 | Signing in its own job in the `release` environment; publishing in another that builds nothing |
| C8 | `scripts/release.sh` retired; `MacApp.version` read from the bundle |
| C9 | CodeQL for the workflow and JavaScript now; Swift once CodeQL supports CI's toolchain |
