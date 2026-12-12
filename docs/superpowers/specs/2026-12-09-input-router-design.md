# The input router: Home Control's remote drives the TV (Phase 1)

**Status:** proposed, and built in the same draft pull request, for the owner to review.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the home screen](2026-12-09-home-screen-design.md) (its key mapping table), and on the overlay of
[Settings and the keyboard](2026-12-09-settings-and-keyboard-design.md) and [the pairing prompt](2026-12-09-pairing-prompt-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Home Control's phone remote is the main remote (D10). Its keys already reach the hub as `key` messages, but nothing on
the TV reacts to them: `mmc-sim` only prints them. The home page, Settings, the keyboard and the pairing prompt all
work with arrow, OK, Back and Home keys, so the missing piece is the input router of §9.4. It is plain logic that
turns Home Control's keys into commands, decides where each goes, and repeats a held key. It can be built as
portable Swift, shared with the Mac app, and tested on Linux end to end.

## Goals

- §9.4's command vocabulary, and Home Control's 22 `RemoteKey`s mapped onto it.
- Long presses: a held arrow repeats like a held keyboard key; a held OK acts once, and on the pairing prompt not at
  all.
- Routing:
  - to the overlay while it has a prompt or the keyboard open, else to the home page;
  - Home to both, so that it always ends on the home screen;
  - volume and power to native code.
- In `mmc-sim`, Home Control's remote moves the focus on the TV in the browser. A new `key` command does the same
  without a Home Control.

## Scope

**In:**
- `RemoteCommand` and `InputRouter` in `MMCHome`, portable.
- A `key` message from the host to a page, which the page handles as its own keydown.
- In `mmc-sim`:
  - the hub's key events go through the router;
  - a `key` command from standard input;
  - native commands are printed, and POWER and WAKEUP change the power state reported to Home Control.
- Tests.

**Out:**
- **The Mac app's sources of input:** the local remote, the game controller and media keys (§9.4 sources 2 to 4).
  They will feed the same router.
- **Service surfaces and their helpers** (Phase 0 decides the engines).
- **Pointer mode and the `keyboard` command's key** (§9.4 leaves the key to the builder; it is a question below).
- **Phone typing** (`text`, §14.7).
- **What volume and power do on a Mac** (§9.6, §9.7: Phase 0 item 6).
- **Any change to protocol v1 or to Home Control.**

## Commands and keys

| Home Control `RemoteKey` | §9.4 command | Goes to | DOM `key` a page receives | Repeats while held |
|---|---|---|---|---|
| `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT` | `up`, `down`, `left`, `right` | page | `ArrowUp`, `ArrowDown`, `ArrowLeft`, `ArrowRight` | yes |
| `DPAD_CENTER` | `ok` | page | `Enter` | no: once |
| `BACK` | `back` | page | `Escape` | no |
| `HOME` | `home` | the overlay if it has input, then the home page | `Home` | no |
| `MENU` | `menu` | page | `ContextMenu` | no |
| `INFO` | `info` | page | `Info` | no |
| `PLAY_PAUSE`, `MEDIA_NEXT`, `MEDIA_PREVIOUS`, `MEDIA_STOP`, `REWIND`, `FAST_FORWARD` | `playPause`, `next`, `previous`, `stop`, `rewind`, `fastForward` | page | `MediaPlayPause`, `MediaTrackNext`, `MediaTrackPrevious`, `MediaStop`, `MediaRewind`, `MediaFastForward` | no |
| `VOLUME_UP`, `VOLUME_DOWN` | `volumeUp`, `volumeDown` | native | — | yes |
| `VOLUME_MUTE` | `mute` | native | — | no |
| `POWER` | `power` | native: toggles display sleep (§9.7) | — | no |
| `WAKEUP` | `wake` | native: wakes the display (§9.7) | — | no |
| `SETTINGS`, `GUIDE`, anything else | none | ignored silently | — | — |

`wake` is a new command next to §9.4's `power` **[designer's call]**: §9.7 gives WAKEUP its own meaning, waking the
display and never putting it to sleep. `SETTINGS` and `GUIDE` stay ignored, as the home screen's open question 5
left them.

**Which page [designer's call]:** the overlay has input while the state has a `prompt` (it takes every key, as its
design says) or a `keyboard`. Otherwise keys go to the home page, the only surface for now. Home goes to the overlay
first, which declines the prompt or closes the keyboard, and then to the home page, which closes its layers and moves
focus to the start: Home always ends on the home screen (§9.4).

## Long presses

Home Control sends `startLong` when a key is held and `endLong` when it is let go; a quick press is one `short`.
**[designer's call]**, matching a held keyboard key, which the pages already handle (`repeat: true`):

- `short`: the command once.
- `startLong`: the command at once.
  - For a repeating command, the router then repeats it as a repeat: after 400 ms, then every 120 ms.
  - Repeating stops at `endLong` for that key, at any other key, when Home Control disconnects, or after 30 s without
    `endLong`. That last one is a safety net for an `endLong` that never comes.
- `endLong` without a `startLong` does nothing.
- A non-repeating command acts once at `startLong`. A held OK therefore activates once, as with a keyboard; Phase 3's
  long-press menu can later read the hold here.
- While the pairing prompt is open, a held OK does nothing at all **[designer's call, pending the owner, 2026-12-11]**:
  the hold arrives after the press began, so it could answer a prompt that appeared just before it. See the
  [pairing prompt](2026-12-09-pairing-prompt-design.md).

## Keys to the pages

- **mmc-sim:** the host sends `{"type":"key","to":"home","key":"ArrowDown","repeat":false}` (or `"to":"overlay"`) as
  a one-shot message, as toasts are sent. A page acts only on keys addressed to it. It dispatches the key on its
  document as a `keydown` event, so it goes through the same code as a key from a keyboard (`keys.js`). A page ignores
  a `key` it does not know.
- **The Mac app:** the same messages, sent to the web view each is addressed to, through its bridge handler
  **[designer's call]**. The MMC's own pages need no synthesized native key events, and service surfaces, which have no
  bridge, will get native key events from the same router later (§9.4).

## mmc-sim

- **Routing:** every hub `key` event goes through the router, and its line is printed as before. A Home Control that
  disconnects stops any repeat.
- **New command, for trying keys without a Home Control:** `{"command":"key","key":"DPAD_DOWN","press":"short"}`.
  `press` is optional and defaults to `short`; `key` is any `RemoteKey` name.
- **Native commands** print `{"event":"command","command":"volumeUp"}`. POWER toggles, and WAKEUP sets, the power
  state reported to Home Control (`MMCState.powerOn`, §9.5), as the Mac app will after display sleep.
- Without `--ui-port`, keys still go through the router: native commands print and change the power state, and page
  keys go nowhere.

## Tests

- **Swift:**
  - all 22 `RemoteKey`s and an unknown one, each command's DOM key, which commands are native and which repeat;
  - routing for each state (nothing open, the keyboard, a prompt, both), including Home to both pages;
  - the router on a sleeper the test drives: `short`, `startLong` with repeats until `endLong`, another key or a
    disconnect stopping a repeat, the 30 s cap, a held OK once, `endLong` alone;
  - the `key` message;
  - `mmc-sim`: the hub's keys and the `key` command reaching the right page, native lines, power toggling.
- **Node:** reading a host's `key` message, and ignoring other pages' and unknown keys.
- **Playwright, WebKit:**
  - the `key` command moves focus on the home page, opens a tile and opens Settings;
  - with the keyboard open, it types;
  - a held arrow repeats and stops at `endLong`;
  - Home closes the keyboard and returns the home page to the start;
  - a pairing prompt answered with `DPAD_CENTER`;
  - end to end, the Home Control stand-in pairs, is welcomed, and its remote keys move the focus on the TV.

## Out of scope (recap)

The Mac's own input sources, service surfaces, pointer mode, the `keyboard` command's key, phone typing, what volume
and power do on a Mac, and any change to protocol v1 or Home Control.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| R1 | The router is portable Swift in `MMCHome`; the Mac app feeds it every source |
| R2 | `wake` joins §9.4's vocabulary for WAKEUP; SETTINGS and GUIDE stay ignored |
| R3 | The overlay gets every key while it has a prompt or the keyboard; else the home page |
| R4 | Home goes to the overlay first, then to the home page |
| R5 | A held arrow or volume key repeats after 400 ms, then every 120 ms, for at most 30 s; other keys act once |
| R6 | Keys reach the MMC's own pages as bridge `key` messages, handled as their own keydown |
| R7 | `mmc-sim` reports POWER and WAKEUP as the power state; volume is printed only |

## Open questions for the owner

1. **The `keyboard` and `pointerToggle` keys.** §9.4 leaves them to the builder. Home Control's remote has no spare
   key. Should a long press of MENU open the keyboard, and a long press of OK toggle the pointer?
2. **Repeat timing.** 400 ms before the first repeat, then every 120 ms. Faster or slower for scrolling long rows later?
3. **SETTINGS and GUIDE.** Still ignored. Should SETTINGS open the MMC's Settings now that it exists?
