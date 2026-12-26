# CI and releases

What runs on every pull request and every push to `main`, how a release is made, and what compares the protocol
fixtures with Home Control's every week. The reasons are in the
[design](../superpowers/specs/2026-12-10-ci-and-releases-design.md).

## Jobs

`.github/workflows/ci.yml`:

| Job | What it does |
|---|---|
| Find out what changed | Decides with `scripts/code-changed.sh` whether a pull request changes anything besides documentation; if not, the jobs that build and test are left out. A push to `main` runs them all. |
| Check commit messages | On a pull request, checks with `scripts/check-commits.sh` that every commit message follows Conventional Commits. |
| Work out the version | Works out the next version from the commits since the last `v*` tag, and with `scripts/ci/plan-version.sh` whether to release it. On a pull request it says, in the run's summary and the comment, what merging would release. |
| Build and test on Linux | `swift build --build-tests` and `swift test`, with a Jellyfin server on loopback for the tests that sign in to one; then, on their own, the checks that the tests' ports stay free while processes are spawned (`FreePortSpawnTests`). |
| Build mmc-sim | One debug `mmc-sim` with its resources, for both browser jobs. |
| Home screen unit tests | `node --test` on the home page's modules. |
| Browser tests (WebKit), Browser tests (Chromium) | The Playwright tests in one engine each, against this run's `mmc-sim`. |
| Jellyfin sign-in | The sign-in through Home Control against the official Jellyfin server on loopback (`scripts/ci/jellyfin-test-server.sh`), with this run's `mmc-sim`; jellyfin-web signed in by the surface's scripts, as one session Home Control can control, and the surface's script that tells whether the page still has it, in WebKit and Chromium; and Home Control playing a clip to it, in Chromium. |
| Build and test on macOS | The package with the Mac app, and its tests, then those port checks on their own; on a crash, the crash report, the window tests on their own (their pages' records, which a crash elsewhere can cut off) and a run one test at a time, never after a failed build, when the test binary would be the build cache's, an older commit's. Then, on the same runner, the app bundle at this run's version, the Jellyfin checks, and a rehearsal of the release's signing: its own script, `scripts/ci/sign-release.sh`, with a throwaway identity and update key. One job, because GitHub's macOS runners can be scarce: a second macOS job for the app sometimes waited for one in vain. |
| Test the CI scripts | shellcheck on `scripts/`, and the tests of the commit and change checks, of the version plan, of the packages' installation, of the summary script, of the workflow's steps for a failed test run, for the version and for signing, and of the [weekly check against Home Control](#check-against-home-control). |
| Dependency review | On a pull request, fails on a vulnerable Swift package or npm package that it adds or changes. |
| Scan the code (actions), (javascript-typescript) | CodeQL on the workflow and the JavaScript; what it finds shows under the Security tab, and on the pull request for its lines. |
| Summarise the run on the pull request | One comment per pull request, replaced on every run (`scripts/pr-summary`). |
| CI passed | The one check `main` should require. It passes only if every job it needs passed, or was left out on purpose. |
| Check the release secrets | On a release only, on Linux, as soon as the version is known: fails, saying which are missing, unless the three secrets and the public key are there. Its one step gets only whether each secret is set, but the runner receives their values, so the job runs no checkout and no action. It records no deployment. |
| Sign the release | On a release only, once the secrets are there: signs the tested app with the identity and its archive with the update key (`scripts/ci/sign-release.sh`). Its signing step is the only one that gets the secrets' values. |
| Release | On a release only: tags the commit, publishes the archive, its signature and the notes, and attests the archive. It builds nothing. |

**Speed.** SwiftPM's build folder is cached per runner, toolchain, configuration and `Package.resolved`; only runs on
`main` save it, pull requests restore it. Playwright's browsers are cached per engine and lockfile, and the Jellyfin
build per version of the script that pins it. A newer push to a
pull request cancels its run; a run on `main` is never cancelled once it has started.

**Ubuntu's packages.** The browsers' system packages and ffmpeg are downloaded on every run, up to 221 MB, by
`scripts/ci/install-packages.sh`. The runner's first mirror sometimes crawls at 80 kB/s, and apt leaves a mirror only
when it fails or falls silent, so in four runs in December 2026 the download took up a job's whole 20 minutes. The
script gives the packages 2 minutes; they usually take about 20 seconds. Then it puts that mirror last (or first
again, when an earlier step of the job had put it last) and gives what is still missing 5 minutes more, and only then
the job fails. When its error says that the mirrors are slow, run the job again; otherwise apt itself failed, and its
own message is in the log. The packages are not cached between runs, because apt checks a file it downloads against
the archive's signed checksums, but one that is there already only by its size.

**Required check.** Make **CI passed** the one required status check for `main` (Settings → Rules, or branch
protection). A new job is enforced by adding it to that job's `needs`, not in the settings.

## Check against Home Control

`.github/workflows/home-control.yml`, a workflow of its own, so it is never a check of a pull request and never in
**CI passed**'s `needs`: Home Control's `main` moves without this repository.

| Job | What it does |
|---|---|
| Compare the protocol fixtures with Home Control's main | Every Monday at 05:23 UTC, and when run by hand: checks out Home Control's `main`, only its copy of the fixtures (a sparse checkout of the directory `scripts/check-fixtures.sh` compares), and runs the script on it. It builds nothing, and its token only reads. |

This repository owns the fixtures ([protocol v1](../protocol/v1/README.md)): a fixture changes here first, and Home
Control copies it afterwards, with the code that speaks it or, for a copy alone, in a `test:` commit that releases
nothing. So the check runs against `main`, not Home Control's releases, which lack newer fixtures by design. Run it by
hand from the Actions tab (Check against Home Control → Run workflow) or with `gh workflow run home-control.yml`; it
can first run once it is on `main`.

**A failed run is the signal**; nothing opens an issue. It shows in the Actions tab, under Check against Home Control,
and GitHub notifies whoever last changed the workflow's schedule, or turned the workflow on again, as their
notification settings say. A run fails in one of three ways. In the first two the comparison ran, and its error names
the Home Control commit it compared and which of the two it was:

- **The fixtures differ** (the script exited 1; the diff is in the log): Home Control has not taken a change made here
  yet, or changed its copy on its own. Copy this repository's fixtures into Home Control's
  `protocols/src/testFixtures/resources/fixtures/mac/v1/`, with the tests that read them, in a Home Control pull
  request. A change made only there comes here first, as a change to the protocol, or is undone there. Until Home
  Control takes a change made here, every run fails: that is the reminder.
- **They could not be compared** (it exited 2; the reason is in the log): a directory is missing, because Home
  Control's copy moved for example, or `diff` could not read a file. If the copy moved, change the path in
  `scripts/check-fixtures.sh` and in the workflow's sparse checkout; a test keeps the two the same.
- **Home Control could not be checked out** (the step "Check out Home Control's main" failed, so "Compare the
  fixtures" was skipped and no error of the workflow's own shows; the reason is in that step's log): Home Control's
  repository moved, was deleted or turned private, its `main` was renamed, or GitHub had a fault. After a fault, run
  it again. If the repository or its `main` moved, change `repository` or `ref` in the workflow's checkout of Home
  Control, and in `scripts/tests/home-control-workflow.test.mjs`, which pins both. If it turned private, the job's
  token cannot read it: give that checkout a token that can, from a secret, or turn the workflow off with
  `gh workflow disable home-control.yml`.

GitHub turns a scheduled workflow off after 60 days without activity in a public repository. If it is off, turn it on
again in the Actions tab, or with `gh workflow enable home-control.yml`.

The end-to-end run against a Home Control build (`scripts/e2e-home-control.sh`) stays local, as the
[CI and server hardening design](../superpowers/specs/2026-12-08-ci-and-server-hardening-design.md) decided: it needs
Home Control built. Contributors run it by hand ([CONTRIBUTING](../../CONTRIBUTING.md#protocol-fixtures)).

## Commits and versions

Every commit message follows [Conventional Commits](https://www.conventionalcommits.org/): `type(scope): description`,
with `!` after the type or scope for a breaking change. Since the last release:

| Commits | Release |
|---|---|
| a `feat` | the minor version: 0.3.0 → 0.4.0 |
| a `fix`, `perf` or `revert`, and no `feat` | the patch version: 0.3.0 → 0.3.1 |
| a breaking change | the minor version while below 1.0: 0.3.2 → 0.4.0. The action works out 1.0.0, and `scripts/ci/plan-version.sh` makes it the next minor version. Reaching 1.0 is a deliberate change to that script. From 1.0 on, the major version |
| only `docs`, `test`, `ci`, `build`, `refactor`, `chore` | nothing |

A revert is listed in the notes under Reverts: `revert: …`, and also git's own `Revert "…"` with its "This reverts
commit …" line. A revert whose "This reverts commit …" line names a commit since the last release is left out with
that commit, and neither releases anything.

The first release is `v0.1.0`. `scripts/build-app.sh` writes the version into the app (`MMC_VERSION`, else the latest
tag), and the app reads it from its bundle.

"Work out the version" fails, and nothing is built or released, when the last `v*` tag is not major.minor.patch, or is
not the version the action counted from: the action finds it in `git log`'s output, where a commit message can read
like a tag. It also fails when the next version is not the last release's next patch, minor or major version (0.1.0
without one), and when `v<version>` is a tag already, on a commit outside the run's history.

## Releases

A push to `main` with releasable commits:

1. **Check the release secrets** (Linux, environment `release`) runs beside the tests, as soon as the version is
   known, and fails, saying which are missing, unless the three secrets and `MMC_UPDATE_PUBLIC_KEY` are there. So the
   job fails within a minute or two of the push, and signing never waits for a macOS runner, which can be scarce, to
   find out; the run itself ends once the tests have. It uses the environment for its secrets only
   (`deployment: false`), so the environment's history records a deployment only for a release that reaches signing.
2. Once that and every test, the app build and the scripts' tests have passed, **Sign the release** (macOS,
   environment `release`) runs `scripts/ci/sign-release.sh` with the secrets in its environment. The script checks
   the update key against `MMC_UPDATE_PUBLIC_KEY`, and that the app is at the release's version and was built with
   that key, imports the identity into a temporary keychain (`scripts/ci/import-signing-identity.sh`), signs the app
   that "Build and test on macOS" built (`scripts/sign-app.sh`), checks that the signature requires the identity's
   certificate, by its SHA-1, and archives and signs it (`scripts/package-release.sh`). The keychain and the key file
   are deleted whatever happens. Every run that builds the app, on every push to `main` and every pull request that
   changes code, runs the same script with a throwaway identity and update key, so the first release is not its first
   run.
3. **Release** tags the commit `v<version>`, publishes `Mac-Media-Center-<version>.zip` and `.zip.sig` with the notes,
   and attests the archive. Anyone can check where it was built:

   ```sh
   gh attestation verify Mac-Media-Center-0.1.0.zip --repo Yukuhu/Mac-Media-Center
   ```

Installed apps find the release and install it while the TV is off
([updates](../superpowers/specs/2026-12-09-updates-and-signing-design.md)).

### Release secrets

Made once, on a Mac, and kept offline as well: a lost identity means every household approves the app and its
permissions again, and a lost update key means installed apps take no more updates.

1. **The identity**, if it does not exist yet, written as a `.p12` at the same time:

   ```sh
   MMC_P12_OUT=~/mmc-identity.p12 MMC_P12_PASSWORD='<a long passphrase>' scripts/make-signing-identity.sh
   ```

   If it exists already, export it from Keychain Access (My Certificates → "Mac Media Center Signing" → Export, as
   `.p12`, with a passphrase).
2. **The update key**, if it does not exist yet:

   ```sh
   swift run mmc-release keygen
   ```

   It writes `~/.config/mac-media-center/update-key` and prints the public half; `swift run mmc-release public-key`
   prints it again.
3. **Into the repository**, best as secrets of a `release` environment whose deployments are limited to `main`
   (Settings → Environments), so that no other branch's run can read them:

   ```sh
   gh secret set MMC_SIGNING_IDENTITY_P12 --env release < <(base64 -i ~/mmc-identity.p12)
   gh secret set MMC_SIGNING_IDENTITY_PASSWORD --env release
   gh secret set MMC_UPDATE_KEY --env release < ~/.config/mac-media-center/update-key
   gh variable set MMC_UPDATE_PUBLIC_KEY --body "$(swift run -q mmc-release public-key)"
   ```

   `MMC_UPDATE_PUBLIC_KEY` is a repository variable, not a secret: every build carries it. Delete `~/mmc-identity.p12`
   once the secret is set, and keep the identity's backup offline.

   Two jobs use the environment, "Check the release secrets" and "Sign the release", so a required reviewer or a wait
   timer on it applies to each. A custom deployment protection rule (one a GitHub App enforces) does not work with
   it: the check uses the environment without a deployment, which such a rule fails.

Until all four are there, a releasable push to `main` fails at "Check the release secrets" and says which are
missing; nothing is signed, tagged or published. Once they are, re-run all of that run's jobs, or push again:
re-running only the failed jobs signs the app the run built, and one built before `MMC_UPDATE_PUBLIC_KEY` was set
carries no key, so it is refused.

## The pull request summary

After every pull request run, CI comments the results: a row per job, each failed test with its message, and the
version merging would release. Each run replaces the comment of the one before. Pull requests from forks get no
comment. Its tests:

```sh
cd scripts/pr-summary && npm ci && npm test
```

## Testing the scripts

```sh
node --test scripts/tests/*.test.mjs
shellcheck scripts/*.sh scripts/ci/*.sh
```
