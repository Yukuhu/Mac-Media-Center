# Jellyfin, part 2: signing in through Home Control

**Status:** built in the same draft pull request, for the owner to review. Follows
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
2. `POST /QuickConnect/Authorize?code=…` with a user's token approves it; an unknown code answers 404.
3. `GET /QuickConnect/Connect?secret=…` says `Authenticated: true` once approved.
4. `POST /Users/AuthenticateWithQuickConnect {Secret}` answers the user, the server's id and an access token. The
   server lists the session under the MMC's device id and name.
5. jellyfin-web keeps its sign-in in `localStorage`: `jellyfin_credentials`, a list of servers, each with its `Id`,
   addresses, `UserId` and `AccessToken`; and its device id in `_deviceId2`. Written before jellyfin-web starts, they
   sign it in: it opens on its home screen, in WebKit and in Chromium, and stays signed in after a reload.

## The sign-in [designer's call]

- **Who talks to Jellyfin:** the MMC itself, in portable Swift (`JellyfinAPI`, on `URLSession`). So mmc-sim signs in
  exactly as the Mac does, and Linux tests it against a real server.
- **As which device:** a random device id the MMC makes once and keeps, and the Mac's name, under the app name
  "Mac Media Center". jellyfin-web is given the same device id (`_deviceId2`) at every load, so that its requests and
  the session it is signed in with are one device.
- **When:** the Jellyfin surface opens (the tile, `mmc:jellyfin`, or a link on the server), Home Control is connected
  with `jellyfin.v1`, and the MMC is not signed in as Home Control's user on Home Control's server. It is signed in
  once a sign-in succeeded for that server and user; the Mac also checks, when jellyfin-web has loaded, that the page
  still holds credentials for them, and forgets the sign-in if it does not (someone signed out in jellyfin-web).
- **Steps:**
  1. initiate Quick Connect, and show the code on the TV;
  2. send Home Control `jellyfinQuickConnect {id, code}`;
  3. ask Jellyfin every 2 seconds whether the code is approved, for at most 5 minutes;
  4. once it is, sign in with the secret;
  5. **check the user:** the user Jellyfin signed in must be Home Control's (`jellyfin.userId`); another user's token
     is dropped, never stored;
  6. hand the credentials to the platform, which signs jellyfin-web in (the Mac: writes them into the page's storage
     and loads `<server>/web/` again);
  7. remember the sign-in (server and user; never the token), and send Home Control `jellyfinClient {deviceId,
     userId}`.
- **Home Control's answer:** an `ok` changes nothing (the polling sees the approval). A failure keeps the code on the
  TV, with what to do instead: approve it in another Jellyfin app under Quick Connect, until it expires. Without an
  answer in time, the same.
- **`jellyfinClient`** goes after a sign-in, and after every `welcome` on a `jellyfin.v1` connection while signed in
  as its user.
- **The token** passes through the MMC once, from Jellyfin to the page. It is never logged, printed (mmc-sim prints
  the user and device only), kept in settings, or shown.

## On the TV [designer's call]

The overlay shows a card above the Jellyfin surface while the sign-in runs:

| State | Title | Body |
|---|---|---|
| asking Jellyfin | Signing in to Jellyfin | One moment… |
| waiting for Home Control | Signing in to Jellyfin | Home Control is approving the code. Code: **215946** |
| Home Control could not | Approve the code | {why}. Approve code **215946** in a Jellyfin app signed in to your account, under Quick Connect. |
| signed in | (the card closes) | |
| failed | Jellyfin sign-in failed | {why}. OK tries again; Back closes. |

The reasons:
- `notSignedIn`: Home Control isn't signed in to Jellyfin.
- `approvalUnsupported`: Jellyfin doesn't let Home Control's sign-in approve codes.
- `unreachable`: Home Control couldn't reach the Jellyfin server.
- `expired`: the code expired.
- a user check that fails: Jellyfin signed in another user than Home Control's.

While the card shows, the remote's keys go to it, not to jellyfin-web. Back closes it and leaves jellyfin-web's own
sign-in page; OK on a failed card tries again.

## mmc-sim

- It signs in against the server Home Control names, with the device id it keeps until it exits, and prints:
  - `{"event":"jellyfinSignIn","step":"code"}`, then `"waiting"`;
  - `{"event":"jellyfinSignedIn","userId":"…","deviceId":"…"}` once signed in;
  - `{"event":"jellyfinSignIn","step":"failed","reason":"…"}` on a failure.

  It prints no code, which is a secret while it lives, and no token.

## Tests

- **Linux, against a stub of Jellyfin's API:**
  - the steps in order;
  - each of Home Control's failures;
  - no answer, and a code that expires;
  - another user's token dropped;
  - `jellyfinClient` after a sign-in and after a welcome;
  - nothing logged or printed with a code or a token.
- **Linux, against a real Jellyfin 12.4 on loopback** (CI downloads the official build, pinned by its checksum):
  - `JellyfinAPI`'s requests;
  - mmc-sim signing in while a Home Control stand-in approves the code with a real user's token.
- **Browser, against the real server's jellyfin-web, in WebKit and Chromium:** the TV layout script and the
  credentials script sign jellyfin-web in, laid out for a TV, and keep it signed in after a reload.
- **Node:** the card's states in the overlay's model.
- **macOS:** the page's storage written and read by the surface, against a stand-in page.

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
