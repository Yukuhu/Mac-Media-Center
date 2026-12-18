# Steam: handing the screen to another app, and taking it back (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 15. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the service surfaces](2026-12-09-service-surfaces-design.md), on [the local remote](2026-12-09-local-remote-design.md)
and on [power, display and volume](2026-12-09-power-display-volume-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Steam is the last Phase 1 item (§21): "the Steam tile with handoff and return (§11.4)". Its tile already shows when
Steam is installed, but OK on it only logs "does not open yet". Steam Big Picture runs in its own window, outside the
MMC's, so the MMC hands the screen over and has to take it back.

## Goals

- OK on the Steam tile opens Steam Big Picture in front of the MMC.
- A game controller plays in Steam as it would without the MMC.
- The screen comes back to the MMC's home screen on:
  - HOME from Home Control;
  - holding the controller's Home button;
  - the Home key of a keyboard-class remote;
  - Steam quitting;
  - the MMC coming to the front any other way.
- Nothing happens on the MMC's hidden pages meanwhile, and the screen does not turn itself off mid-game.
- Home Control sees `currentApp` `steam`.

## Scope

**In:**
- Handoff in the host and the router, portable and tested on Linux.
- The Mac app: opening the app, watching it, taking the screen back.
- Reading the controller in the background while Steam is in front.
- A global hotkey for the Home key while Steam is in front.
- `mmc-sim` lines and a command, browser tests, docs.

**Out:**
- **Sending Home Control's other keys into Steam:** it needs the Override permission (§6.3). The phone's remote does
  only HOME, POWER and the volume while Steam is in front; the controller does the rest.
- **Netflix in Safari and Apple's TV app** (§11.4): Phase 4 and later. This phase makes handoff work for any `app`
  tile; Steam is the one there is.
- **Pairing during handoff:** a prompt shows on the MMC's overlay, which is behind Steam, and times out; Home Control
  can ask again once the home screen is back. Meanwhile only HOME reaches it, which declines it as the screen comes
  back. If the MMC comes back while it is still open, its arm starts again (below).

## Handing over [designer's call]

- OK on a tile that opens an app (`app` in the registry) hands over: the host reports what is in front as
  `handoff(steam)`, Home Control hears `currentApp` `steam`, and the platform opens the tile's link
  (`steam://open/bigpicture`), which brings Steam to the front.
- **While Steam is in front:**
  - HOME, from Home Control or the Mac's keyboard, takes the screen back;
  - POWER, WAKEUP and the volume keys do what they always do;
  - every other key is dropped: the MMC cannot send it to Steam, and nothing may move on the hidden pages;
  - the idle time stops: playing sends the MMC no keys, and the screen must not turn off mid-game. It starts again on
    return.
- A link from Home Control, or a key while the screen is off, still does what it does: a link opens its surface, which
  also takes the screen back.

## Taking the screen back [designer's call]

- The platform hides Steam and brings the MMC to the front, which shows the home screen; the host reports the home
  screen's `currentApp`.
- **A pairing prompt that waited behind Steam [owner, 2026-12-12]:** nobody saw it, and
  its first second is long over, so the next OK, such as a controller's A after quitting a game, would answer it. When
  the MMC is in front again with a prompt open, the prompt's arm starts again: it takes no OK for a second on the page
  and no Allow for half a second on the host, as a new prompt
  ([pairing prompt](2026-12-09-pairing-prompt-design.md), P10). Every way back counts (HOME, the platform's word, a
  link or Jellyfin's playback bringing a surface to the front): the host ends a handoff in one place, which starts the
  arm again first.
- **Cooperative activation:** since macOS 14 an app cannot be sure to take the front from another (§6.3, T3-F22).
  Hiding Steam first leaves the MMC next in line. Whether that is enough is Phase 0 item 4; if it fails, the log says
  so.
- **The log of a refused take-back [builder]:** after asking to come to the front, the MMC waits up to 2 s to be the
  active app. If it is not, the log says that the MMC did not come to the front from the app handed over to, named by
  its bundle identifier (`com.valvesoftware.steam`), never by a title, or as "the app handed over to" when macOS named
  no app for the link. A new handoff within those 2 s stops the wait: the MMC is meant to be behind then.
- **When the screen comes back by itself:** Steam quitting, or the MMC brought to the front some other way, also
  returns: the platform tells the host, which shows the home screen and reports it.

### The controller

- While Steam is in front, the MMC reads the controller in the background (`shouldMonitorBackgroundEvents`, §6.3), and
  Steam reads it too. The MMC ignores every control but one: **holding the Home button for one second** takes the
  screen back. A short press stays Steam's, which opens its own menu with it.
- Back on the home screen, the controller drives the MMC as before.

### A keyboard-class remote

- While Steam is in front, the MMC registers the **Home key** as a global hotkey (Carbon's `RegisterEventHotKey`,
  which needs no permission, §6.3), so that Home takes the screen back from Steam too. The hotkey goes as soon as the
  screen is back, so Home is the Mac's own key again elsewhere.
- The remote's other keys reach Steam as a keyboard's do: Steam is the app in front.

## mmc-sim

- OK on the Steam tile (with `--installed-app com.valvesoftware.steam`) prints the `open` line as before, then
  `{"event":"front","handoff":"steam"}`.
- `{"command":"handoffEnded"}` stands in for Steam quitting, or the MMC brought back: it prints
  `{"event":"front","surface":"home"}`.
- During handoff, keys other than HOME and the native ones print nothing.

## Tests

- **Swift, on Linux:**
  - OK on an app tile hands over: the front, `currentApp`, and the link;
  - during handoff: page keys are dropped, HOME returns, POWER and the volume still act;
  - the idle time stops during handoff and starts again on return;
  - the end of a handoff from the platform returns once;
  - a pairing prompt behind the app: every key but HOME delivered nowhere, HOME to the overlay first; once the MMC is
    back, by the platform's word, by HOME or by a link, no Allow for its arm, then an Allow taken;
  - a link from Home Control during handoff opens its surface;
  - `mmc-sim`'s line and command.
- **Playwright, WebKit:** with Steam's tile shown, OK hands over, Home Control's arrows move nothing on the home page,
  and HOME brings it back at its start. With `--pairing tv`, a prompt that came during the handoff takes no OK for a
  second once `handoffEnded` brings the home screen back.
- **Swift, on CI's macOS job:**
  - the Home hotkey registers and goes away;
  - a controller made in software, while Steam is in front, returns only when its Home button is held for a second,
    and its other controls do nothing;
  - a take-back's check, with the test saying whether the MMC is active and which app was handed over to: it finds
    the MMC in front at the third look and logs nothing; when the MMC never comes within the wait, the line it logs
    names that app by its bundle identifier, or says "the app handed over to" when there is none; a new handoff, to an
    app that is not installed, stops it, and nothing is logged.

## Checked by hand on a Mac

1. OK on the Steam tile opens Big Picture; a controller plays a game.
2. Holding the controller's Home button for a second brings the home screen back; a short press opens Steam's menu.
3. HOME on Home Control brings the home screen back, from Big Picture and from a game (Phase 0 item 4).
4. A keyboard-class remote's Home key brings it back; elsewhere, the Home key does what it did.
5. Quitting Steam brings the home screen back.
6. An hour of play with the controller: the screen stays on.
7. Where HOME leaves Steam in front (item 3 fails), the app's log says, about 2 s later, that the MMC did not come to
   the front from `com.valvesoftware.steam`. Where the home screen comes back, it says nothing of it.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| H1 | Any `app` tile hands over; Home Control sees its id as `currentApp` |
| H2 | During handoff: HOME returns, POWER, WAKEUP and the volume act, every other key is dropped |
| H3 | The idle time stops during handoff |
| H4 | Taking back: hide the other app, bring the MMC to the front |
| H5 | The controller's Home button held for a second returns; a short press stays the game's |
| H6 | A global hotkey on the Home key, only while handed over |
| H7 | The other app quitting, or the MMC brought to the front, returns |
| H8 | A pairing prompt that waited behind the other app arms again when the MMC is back **[owner, 2026-12-12]** |

## Open questions for the owner

1. **The controller's way back.** Holding Home for a second, as chosen, or a combination such as Home with Back, which
   Steam does not use?
2. **Pairing during handoff.** Should a pairing prompt take the screen back from Steam, so that it can be seen?
