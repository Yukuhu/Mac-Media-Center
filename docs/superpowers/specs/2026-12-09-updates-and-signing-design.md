# Updates and signing: one identity, one key, and an updater (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 14. Its open questions for the owner are still open.
Releases are now made by CI rather than by `scripts/release.sh` on the owner's Mac: see
[CI and releases](2026-12-10-ci-and-releases-design.md), which also takes the version from the release instead of
`MacApp.version`. Everything else here stands.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the Mac app shell](2026-12-09-mac-app-shell-design.md) and on
[power, display and volume](2026-12-09-power-display-volume-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Phase 1 ends with "the fixed self-signed signing identity and the update-signing key (they can never change later),
and the in-app updater, so every build that reaches a household can update itself" (§21). Today the app is signed ad
hoc, so macOS forgets its permissions with every build (§6.4), and a build that reaches the TV stays as it is.

## Goals

- Every release is signed with **one self-signed code-signing identity** that the owner makes once and keeps. macOS
  ties permissions and Keychain access to it; whether they survive an update is Phase 0's question (§6.4, D15).
- Every release archive is signed with **one Ed25519 update key**, whose public half each build carries.
- The app checks GitHub Releases, downloads a newer release, checks it, and **installs it while the TV is off**, so
  that nobody watching sees a restart.
- The owner makes a release with one script, on their Mac.
- Nothing secret, and no account name, is in the repository.

## Scope

**In:**
- A script that makes the signing identity in the owner's login keychain.
- `mmc-release`, a small portable tool: it makes the update key, signs an archive and checks a signature.
- `scripts/build-app.sh` signing with the identity, and writing the update settings into the bundle, when given them.
- `scripts/release.sh`, which builds, signs, archives and publishes a release.
- The updater: portable logic, tested on Linux, and the Mac app's side.
- CI signing the app with a throwaway identity, to prove the script path.
- Tests, docs.

**Out:**
- **Notarization and a Developer ID:** only if the self-signed identity loses permissions on update (D15).
- **An update screen on the TV:** updates install by themselves while the TV is off; open question 2.
- **Rolling back** a release the owner regrets: the owner publishes a newer one.
- **Pre-releases and channels:** the updater follows GitHub's latest release only.

## The signing identity [designer's call]

- `scripts/make-signing-identity.sh` makes a self-signed certificate for code signing ("Mac Media Center Signing", 10
  years) and its private key, imports both into the login keychain, and trusts the certificate for code signing for
  the owner (macOS asks for the password once): `codesign` signs only with a trusted identity. It prints the
  certificate's SHA-1, which is what macOS ties permissions to. It refuses to make a second one.
- The owner keeps a backup of it (the script says how: export from Keychain Access with a passphrase, kept offline). A
  lost identity means every household approves the app and its permissions once more, by hand.
- `scripts/build-app.sh` signs with it when `MMC_SIGNING_IDENTITY` names it, and ad hoc otherwise, as today, for
  development builds.

## The update key [designer's call]

- `mmc-release keygen` makes an Ed25519 key pair. The private key goes to a file outside the repository
  (`~/.config/mac-media-center/update-key` unless told otherwise), readable by its owner only; the public key is
  printed, in base64.
- `mmc-release sign <archive>` prints the archive's signature; `mmc-release verify` checks one. Both are portable, on
  swift-crypto, which the project already uses.
- The public key and the repository releases come from are written into the bundle's `Info.plist`
  (`MMCUpdatePublicKey`, `MMCUpdateRepository`) by `scripts/build-app.sh`, from `MMC_UPDATE_PUBLIC_KEY` and
  `MMC_UPDATE_REPOSITORY`. A build without them, such as every development build, does not update itself.

## A release [designer's call]

`scripts/release.sh`, run by the owner on their Mac, with `gh` signed in:

1. builds the app with the identity and the update settings;
2. archives it with `ditto` as `Mac-Media-Center-<version>.zip`;
3. signs the archive with the update key, as `Mac-Media-Center-<version>.zip.sig`;
4. checks the signature and the app's code signature;
5. publishes both as the GitHub release `v<version>`, once the owner confirms.

The version is `MacApp.version`, as the bundle already gets it.

## The updater [designer's call]

**Checking:** a minute after the app starts, then once a day, it asks GitHub for the latest release of the repository
in `Info.plist`. A draft or a pre-release is never the latest. A release is a candidate when its tag is a newer version
than the running one, and it has both assets.

**Before installing**, every one of these must hold, or the release is skipped until a newer one appears, and the log
says why:

1. The archive's Ed25519 signature checks out with the public key the running app carries.
2. The archive holds exactly one app, `Mac Media Center.app`.
3. Its bundle identifier is the running app's, and its version is the release's, and newer.
4. Its code signature satisfies the running app's designated requirement: the same identity signed it.

**A refused release is remembered [owner, 2026-12-12]:** the app keeps the version of a release that fails one of these
four checks in its defaults (`updateRefusedVersion`). That release, and any older one, is then skipped without being
downloaded, at every later check and after a restart. A newer release is checked as usual. The log says why once, when
the release is refused; each later launch says once, at its first check, that the release is skipped.

A refusal is meant to be a fault of the release itself. One case is not told apart: check 4 also fails when the
running app's own code signature cannot be read, as when the app was moved while it runs, and that release is then
remembered too, until a newer one appears **[builder]**. These are failures, not refusals: nothing is kept, and the
next check tries again **[owner, 2026-12-12]**:

- a download that fails, that answers with an HTTP status other than 200, or that is not the size GitHub's release
  gives, for the archive or its signature; the sizes are compared before the signature is checked;
- an archive that `ditto` cannot unpack, which a full disk on the Mac can cause;
- the update's folder next to the app, when it cannot be emptied or made.

**A newer release replaces a staged one [builder]:** an update still waiting for the screen to turn off is dropped
as a newer release is unpacked into its folder, before the newer one's last checks. If the newer one is then refused
or fails, nothing is staged, and nothing installs until a check stages a release that passes every check.

**Installing [designer's call]:** only while the screen is off and nothing plays, so that nobody sees the restart (the
service in front pauses as the screen turns off, [W12](2026-12-14-jellyfin-wake-and-reload-design.md), so a film left
running does not put an install off): when POWER or the idle time turns the screen off, or at a check while it is off,
whatever the check found: an update staged earlier installs even when the check failed or skipped a newer release
**[builder]**. The app hands a small script the new app's path and its own process id, and quits. The script waits for
it to end, moves the running app aside, moves the new one in its place, opens it, and removes the old one. If a move
fails, it puts the old app back and opens it. The new app starts with the screen off, as the old one left it. It reads
whether the display sleeps as it starts, and tells the updater as well as the host, so that its next update installs at
a check without the screen turning on first **[builder]**.

**When it cannot stage an update or start its script** (the app's folder is not writable, say), it logs why and tries
again at the next check; it never asks for a password, which a TV cannot answer.

**An install that fails [owner, 2026-12-12]:** before it quits, the app keeps the version it installs in its defaults
(`updateInstallingVersion`). The app that starts next clears it. If that app is older, the script put the old app back:
it logs that the update did not install, and does not install at its first check, a minute later with the screen
still off. It tries again once the screen turns on or off, or at the next day's check, so that an install that keeps
failing costs a restart a day, not one a minute.

**What it costs:** one request to GitHub's API a day (well under its limit for an address), and the archive once per
release.

## Tests

- **Swift, on Linux:**
  - versions: parsing (`0.2.0`, `v0.2.0`), ordering, and refusing anything else;
  - GitHub's release: reading it, and choosing a candidate (newer only, both assets, by name);
  - signatures: a key made, an archive signed and checked, a changed archive or another key refused, a malformed
    signature or key refused;
  - the install script, run for real on Linux with stand-ins for the two apps: it swaps them, opens the new one, and
    puts the old one back when a move fails;
  - an install that failed: an app older than the version kept finds it once, and the updated app finds nothing;
  - when to install: only with the screen off and nothing playing;
  - a refused release: the signature, one app, identifier and version, and code signature refusals are remembered,
    while a download that is not whole and an archive that cannot be unpacked are not; a download is whole only when
    it answered 200 with the size the release gives; both downloads are found whole before the signature is checked,
    so a download cut short with a bad signature is not whole rather than refused; a check stages only a release newer
    than the update staged and the one refused, keeps the staged one otherwise, and skips the refused one and older;
    the refused version is kept in the defaults, and anything else kept there is ignored;
  - `mmc-release`, its commands run in the test process: `keygen` writes the key file and will not replace it;
    `public-key` prints the file's public half; `verify` passes for what `sign` printed, written next to the archive
    as its `.sig`, and exits with status 1 for a changed archive or another key's signature.
- **Swift, on CI's macOS job:** the update settings are read from a bundle's `Info.plist`, and none means no updater;
  the running app's designated requirement is read; an app signed ad hoc with Calculator's bundle identifier
  satisfies its own requirement, but not Calculator's, and Calculator does not satisfy the ad hoc app's; an archive
  that holds more than the app is refused and remembered, and one that `ditto` cannot unpack is not; an updater made
  while the screen is off may install at once, one made while it is on only once it turns off, and neither while
  something plays; a network error is logged by its code, without the link it failed on.
- **Not tested:** no test runs a whole check, as it asks GitHub. That a refused release is kept in the defaults and
  skipped is checked by hand (3 and 4 below), as is the app telling the updater that the screen is off as it starts
  (5). That a check's network errors are logged through `Updater.logged` is not checked.
- **CI's macOS job** makes a throwaway signing identity in a temporary keychain, builds the app with it, and checks
  that the signature names that identity's certificate.

## Checked by hand on a Mac

1. `scripts/make-signing-identity.sh`, then two builds signed with it: the second keeps the permissions and the
   Keychain access the first was given (Phase 0 item 3).
2. A release published by CI: an older build installed in `/Applications` finds it, downloads it, and installs it the
   next time the screen turns off; the old app quits by itself, and the new one comes back within a minute, with the
   screen off and Home Control connected.
3. A release with a wrong signature, or an app signed ad hoc, is skipped, and the log says why.
4. After 3, the next day's check downloads nothing and logs nothing more of that release. After a restart, its first
   check downloads nothing either, and the log says once that the release is skipped. A newer release with a good
   signature is then downloaded and installed.
5. An app opened while the screen is off, as an update leaves it, installs a newer release at its first check, a
   minute after it starts, with the screen still off.
6. With the installed app locked (`chflags uchg`), so that the script cannot move it: the old app comes back, its log
   says that the update did not install, and it does not quit again at its first check while the screen stays off.
   Turning the screen on and off tries once more. `chflags nouchg` afterwards.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| U1 | The project's own updater on GitHub Releases, not Sparkle: its dialogs need a mouse, and most of ours is tested on Linux |
| U2 | One self-signed identity, made by a script into the login keychain; development builds stay ad hoc |
| U3 | One Ed25519 update key, its private half in a file outside the repository, its public half in each release's `Info.plist` |
| U4 | Four checks before installing: archive signature, one app, identifier and version, code signature |
| U5 | Install only while the screen is off and nothing plays; never ask for a password |
| U6 | Check a minute after start and once a day; follow GitHub's latest release only |
| U7 | The release repository and the public key are written into the bundle at release time, never committed |
| U8 | A release refused by one of the four checks is remembered by version and skipped until a newer one; a failed download, an archive that cannot be unpacked or a folder that cannot be emptied or made is tried again at the next check **[owner, 2026-12-12]** |

## Open questions for the owner

1. **The bundle identifier.** Permissions and Keychain access are tied to it as much as to the identity, so it can
   never change once a release is out. Keep `io.github.mac-media-center.app`, or choose another now?
2. **Showing updates on the TV.** Installing while the TV is off needs no screen. Should Settings' About also say
   "Updated to 0.2.0", or that an update is waiting for the TV to be off?
3. **Pre-releases.** Should the owner's own Mac be able to follow pre-releases, to try a build before households get
   it?
