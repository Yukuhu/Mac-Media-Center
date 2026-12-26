# Jellyfin, part 2: signing in through Home Control

**Status:** built, and merged on 2026-12-10 as pull request 22; this document says what was built. Follows
[part 1](2026-12-10-jellyfin-design.md), whose protocol messages it now uses, and design §12.1 and §14.9. Everything
marked **[designer's call]** may still be changed.

## Why

Part 1 opens jellyfin-web on the TV, laid out for a TV, but signed out: someone has to type a password with the
on-screen keyboard, or approve jellyfin-web's Quick Connect code from another Jellyfin app. Home Control already knows
the household's Jellyfin user. With it, the TV signs in by itself: the MMC asks Jellyfin for a Quick Connect code,
Home Control approves it with its own Jellyfin credential, and the MMC signs jellyfin-web in.

## Settled by the owner

- Part 2 is tested against a real Jellyfin server: the official Linux build, on loopback, in this project's tests and
  CI.

## What was checked against Jellyfin 12.4 first

On a Jellyfin 12.4 server on loopback, with its own jellyfin-web, before this design:

1. `POST /QuickConnect/Initiate`, with the MMC's `Authorization` header (`Client`, `Device`, `DeviceId`, `Version`),
   answers a `Code` of 6 digits and a `Secret`.
2. `POST /QuickConnect/Authorize?code=…` with a user's token approves it, with or without `userId`. With an
   administrator API key it approves it when the request names the user (`userId=<user id>`), and answers 400 without
   `userId` (checked afterwards, on 2026-12-10); Home Control always sends `userId`, so its API-key setups approve
   too. An unknown code answers 404, a code approved before 500, and a rejected credential 401.
3. `GET /QuickConnect/Connect?secret=…` says `Authenticated: true` once approved.
4. `POST /Users/AuthenticateWithQuickConnect {Secret}` answers the user, the server's id and an access token. The
   server lists the session under the MMC's device id and name.
5. jellyfin-web keeps its sign-in in `localStorage`: `jellyfin_credentials`, a list of servers, each with its `Id`,
   addresses, `UserId` and `AccessToken`; and its device id in `_deviceId2`. Written before jellyfin-web starts, they
   sign it in: it opens on its home screen, in WebKit and in Chromium, and stays signed in after a reload.

## The sign-in [designer's call]

- **Who talks to Jellyfin:** the MMC itself, in portable Swift (`JellyfinAPI`, on `URLSession`). So mmc-sim signs in
  exactly as the Mac does, and Linux tests it against a real server.
- **As which device:** a random device id the MMC makes once and keeps, and the Mac's name, under jellyfin-web's own
  client name, "Jellyfin Web". jellyfin-web is given the same device id (`_deviceId2`) at every load, so that its
  requests and the session it is signed in with are one device. (Built first as the client "Mac Media Center", which
  split jellyfin-web into two sessions that Home Control could not control; corrected by
  [part 3](2026-12-10-jellyfin-playback-design.md#one-session-designers-call).)
- **When:** the Jellyfin surface opens (the tile, `mmc:jellyfin`, or a link on the server), Home Control is connected
  with `jellyfin.v1`, and the MMC is not signed in as Home Control's user on Home Control's server. It is signed in
  once a sign-in succeeded for that server and user; the Mac also checks, when jellyfin-web has loaded, that the page
  still holds credentials for them, and forgets the sign-in if it does not (someone signed out in jellyfin-web).
  One sign-in runs at a time: whether one runs is asked, and a new one started, in one step, so that the surface
  opening just as Home Control names its server starts one, not two that each take a code (seen in CI, 2026-12-12).
- **Steps:**
  1. initiate Quick Connect, and show the code on the TV;
  2. send Home Control `jellyfinQuickConnect {id, code}`;
  3. ask Jellyfin every 2 seconds whether the code is approved, for at most 5 minutes. A poll that gets no answer, or a
     status of 500 or above such as a reverse proxy's 502, leaves the code on the TV; 30 seconds of such failures end
     the sign-in (J29);
  4. once it is, sign in with the secret, and again 2 seconds later when that request fails in the same way: the same 30
     seconds hold for it. Meanwhile the card says to wait (`starting`), without the code, which no one is to approve
     again. An approved code no longer runs out, and Home Control's answer no longer changes the card;
  5. **check the user:** the user Jellyfin signed in must be Home Control's (`jellyfin.userId`); another user's token
     is dropped, never stored;
  6. hand the credentials to the platform, which signs jellyfin-web in (the Mac: writes them into the page's storage
     and loads `<server>/web/` again). The page written to still runs jellyfin-web, which read `jellyfin_credentials`
     when it started and writes its copy back whole, as its first connection ends, for one: a copy without the token.
     So the script that writes the sign-in also stops that page from writing or removing `jellyfin_credentials` until
     it is replaced (J17). Without that, a sign-in made while jellyfin-web was still starting was lost now and then in
     CI: the page came back signed out. On the Mac, `checkJellyfinPage` would then find no sign-in and start another;
  7. remember the sign-in (server and user; never the token), and send Home Control `jellyfinClient {deviceId,
     userId}`.
- **Home Control's answer:** an `ok` changes nothing (the polling sees the approval). A failure keeps the code on the
  TV, with what to do instead: approve it in another Jellyfin app under Quick Connect, until it expires. Without an
  answer in time, the same.
- **`jellyfinClient`** goes after a sign-in, and whenever Home Control's `jellyfin` names the server and the user the
  MMC is signed in as (`HomeHost.heard`). Home Control sends `jellyfin` after every `welcome` on a `jellyfin.v1`
  connection, so it hears the device on each one; a Home Control that names no server hears none.
- **The token** passes through the MMC once, from Jellyfin to the page. It is never logged, printed (mmc-sim prints
  the user and device only), kept in settings, or shown.

## On the TV [designer's call]

The overlay shows a card above the Jellyfin surface while the sign-in runs:

| State (`step`) | Title | Body |
|---|---|---|
| asking Jellyfin for a code, or once more to sign in with an approved one (`starting`) | Signing in to Jellyfin | One moment… |
| waiting for Home Control (`waiting`) | Signing in to Jellyfin | Home Control is approving the code. Code **215946** |
| Home Control could not (`approveElsewhere`) | Approve the code | {why} Approve it in a Jellyfin app signed in to your account, under Quick Connect. Code **215946** |
| signed in | (the card closes) | |
| failed (`failed`) | Jellyfin sign-in failed | {why} OK tries again. Back closes this, and Jellyfin asks you to sign in itself. |

The reasons (`reason`), from Home Control's `reasonCode` or the MMC's own steps:
- `notSignedIn`: Home Control isn't signed in to Jellyfin.
- `approvalUnsupported`: Jellyfin doesn't let Home Control's sign-in approve codes.
- `unreachable`: the Jellyfin server didn't answer.
- `expired`: the code expired. A 404 to a request that uses the code (the poll, and the sign-in with the secret) is
  one Jellyfin no longer knows.
- `noAnswer`: Home Control didn't answer within 15 seconds.
- `otherUser`: Jellyfin signed in another user than Home Control's.
- `quickConnectOff`: Quick Connect is turned off on the server (it answered 401 or 403 to the code).
- `failed`: anything else. A 404 to Quick Connect's start (`/QuickConnect/Initiate`) is one: no Quick Connect at the
  server's address, such as a wrong base path. No code was shown, so it is not `expired` [owner, 2026-12-13].

Home Control's failures carry `notSignedIn`, `approvalUnsupported`, `unreachable`, `expired` or `failed`: with any of
them, and with `noAnswer`, the card asks for the code to be approved elsewhere, and the MMC keeps asking Jellyfin until
the code expires. The MMC's own failures end on the failed card; a poll or a sign-in that Jellyfin did not answer is one
only after 30 seconds of them (J29).

While the card shows, the remote's keys go to it, not to jellyfin-web. Back or Home close it and leave jellyfin-web's
own sign-in page; OK on a failed card tries again, and on any other closes it. Leaving the Jellyfin surface stops the
sign-in.

## mmc-sim

- It signs in against the server Home Control names, with a device id it makes when it starts and the name it was
  given, and prints each state of the card:
  - `{"event":"jellyfinSignIn","step":"starting"}`, then `"waiting"`, or `"approveElsewhere"` with a `reason`;
  - `{"event":"jellyfinSignIn","step":"failed","reason":"…"}` on a failure, and `"closed"` when the card closes;
  - `{"event":"jellyfinSignedIn","serverId":"…","userId":"…","deviceId":"…"}` once signed in.

  It prints no code, which is a secret while it lives, and no token. Its overlay page shows the card, code included.

## Tests

- **Linux, against a stub of Jellyfin's API:**
  - the steps in order;
  - each of Home Control's failures;
  - no answer, and a code that expires;
  - a poll that fails, and the code approved after it; a sign-in with the approved code that fails, and is sent again; a
    server that fails for 30 seconds, on a clock the test moves; and each answer that ends the sign-in at once;
  - Jellyfin's answer to a sign-in that was stopped, which comes while the next one runs;
  - a server that takes a request and never answers it, over HTTP: the request ends at its timeout;
  - a 404 to the start fails the sign-in (`failed`), and a 404 to the poll and to the sign-in with the secret is
    `expired`, over HTTP against a server on loopback that answers 404 to everything, once it has read the request's
    body;
  - another user's token dropped;
  - `jellyfinClient` after a sign-in and after a welcome;
  - nothing logged or printed with a code or a token.
- **Against a real Jellyfin 12.4 on loopback.** `scripts/ci/jellyfin-test-server.sh` downloads the official build,
  pinned by its checksum, starts it on loopback with discovery off, and runs its startup wizard with one user and a
  password made for the run.
  - Swift, in CI's Linux job (`JellyfinServerTests`): `JellyfinAPI`'s requests, the sign-in with one secret twice, an
    unknown secret, and the host signing in while a Home Control stand-in approves the code with the user's own token.
  - Browser, in CI's "Jellyfin sign-in" job, in WebKit and Chromium (`Tests/HomeUI/jellyfin-server`):
    - mmc-sim signs in through a Home Control stand-in; the overlay shows the code; Home Control hears
      `jellyfinClient`; Jellyfin lists the MMC's device;
    - Home Control answers `approvalUnsupported`, and the code read off the TV is approved in another Jellyfin app;
    - a code another user approves signs no one in (`otherUser`);
    - jellyfin-web, with the surface's scripts, opens signed in as the MMC's device, laid out for a TV, and stays
      signed in after a reload.
- **Node:** the card's states and keys, and the surface's scripts against a stand-in storage.
- **Browser, with mmc-sim alone:** a server that does not answer, OK trying again and Back closing the card.
- **macOS:** the surface's setup script and the sign-in and check scripts, against a stand-in page.

## Checked by hand on a Mac (needs Home Control's side)

1. With Home Control signed in to Jellyfin, opening Jellyfin shows the code, then jellyfin-web signed in as Home
   Control's user, under the Mac's name.
2. After a restart of the app, jellyfin-web is still signed in, and no card shows.
3. Signing out in jellyfin-web, then opening Jellyfin again, signs in again through Home Control.
4. With Home Control unable to approve, the code on the TV can be approved in Jellyfin's app on a phone.

## Out of scope

- **Keeping jellyfin-web alive while hidden:** part 3, with playback (§12.2).
- **Signing out:** from jellyfin-web's own menu, which the next opening notices.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| J7 | The MMC runs Quick Connect itself, in portable Swift, and hands jellyfin-web its credentials |
| J8 | One device id per install, shared with jellyfin-web through `_deviceId2` |
| J9 | Only Home Control's user may be signed in; another user's token is dropped |
| J10 | The code shows on the TV, so that it can be approved elsewhere when Home Control cannot |
| J11 | The token is never kept by the MMC: jellyfin-web keeps it, as it would after a typed sign-in |
| J12 | CI runs the official Jellyfin build, pinned by checksum, on loopback |
| J17 | The page signed in keeps no copy of its own: from the sign-in until it is loaded again, it writes and removes no `jellyfin_credentials` but the MMC's |
| J29 | A poll that fails in a way that may pass leaves the code on the TV, where it can still be approved, and the sign-in with an approved code is sent again after such a failure: Jellyfin 12.4 answers the same secret with the same token each time (checked on 2026-12-26). 30 seconds of such failures end the sign-in: Wi-Fi has connected again and a reverse proxy has restarted by then, and on a server that is gone for longer no one can approve the code either. The request for a code is not sent again: when it fails, nothing is lost yet, and OK on the failed card tries again |
