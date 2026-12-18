# The local remote: a Bluetooth remote, a game controller and media keys (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 12. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the input router](2026-12-09-input-router-design.md) and on [the Mac app shell](2026-12-09-mac-app-shell-design.md),
whose "Local keys" this replaces.
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

A local remote is a required accessory **[owner, D16]**: it drives the TV when Home Control or the phone is not at
hand, and it is how the TV answers a pairing prompt before Home Control is paired. Today only the Mac's own arrows,
Return, Escape and Home reach the input router. A Bluetooth media remote also has media keys, which macOS sends
elsewhere (§6.3), and a game controller is not read at all.

## Goals

- A **keyboard-class Bluetooth remote** (arrows, Enter, Esc, media keys) drives the TV as Home Control's remote does,
  from the first start: in the pairing prompt, on the home screen when Home Control is unreachable, and over a
  service.
- Its **media keys** (play/pause, next, previous, stop, fast-forward, rewind) reach the input router.
- A **game controller** (Xbox, PlayStation, Switch Pro, MFi) drives it too, pointer mode and the on-screen keyboard
  included.
- No macOS permission is needed for any of it.

## Scope

**In:**
- The contextual Menu key of a keyboard-class remote, added to the Mac's own keys.
- Media keys through macOS's Now Playing commands.
- A game controller's buttons, D-pad and left stick, mapped portably and tested on Linux.
- `mmc-sim` commands that press a controller's buttons and media keys, for browser tests.
- Tests, docs.

**Out:**
- **The remote's own power and volume keys:** macOS keeps them (below).
- **Keys macOS does not turn into key events,** such as a remote's own Home or Back (HID consumer keys). Reading them
  needs Input Monitoring (§6.3); open question 1.
- **The Siri Remote:** best effort only (§9.4), and it needs Input Monitoring too (T3-F36).
- **Controller input while another app is in front** (`shouldMonitorBackgroundEvents`, §6.3): it comes with the
  handoff to Steam (§11.4), which decides what the controller does there.

## A keyboard-class remote

The Mac's own keys stay as they are: the arrows, Return (and the keypad's Enter), Escape and Home feed the router
(shell design, "Local keys"). One key is added **[designer's call]**:

| Key | macOS key code | Remote key |
|---|---|---|
| Contextual Menu (a PC keyboard's Menu key, which many media remotes send) | 110 | `MENU` |

It is a short press each time, as Return is (pointer mode design, P2): a key that goes down sends at once, so a quick
press over a service would otherwise open the on-screen keyboard. A keyboard-class remote therefore has no long press:
over a service, pointer mode and the on-screen keyboard need Home Control or a game controller (open question 3).

**What macOS keeps:**
- **Volume keys:** macOS changes its own output volume and shows its own indicator; on HDMI it shows that it cannot.
  This is what the MMC does for Home Control's volume keys (power, display and volume design), so the result is the
  same.
- **The power key:** macOS decides what it does: it may put the whole Mac to sleep, which takes it off the network.
  The hand check below finds out; open question 2.
- **Home and Back keys** that a remote sends as HID consumer keys (AC Home, AC Back) are not key events at all. A
  remote that sends Esc for Back works today.

## Media keys

macOS sends a remote's media keys to the current Now Playing app only, through `MPRemoteCommandCenter`, and an app
must set its playback state to be one; otherwise they launch Music (§6.3, T3-F37).

- The Mac app registers handlers for these commands and turns each into a remote key, as a short press
  **[designer's call]**:

  | Now Playing command | Remote key |
  |---|---|
  | play, pause, toggle play/pause | `PLAY_PAUSE` |
  | next track | `MEDIA_NEXT` |
  | previous track | `MEDIA_PREVIOUS` |
  | stop | `MEDIA_STOP` |
  | seek forward (when it begins) | `FAST_FORWARD` |
  | seek backward (when it begins) | `REWIND` |

- **The playback state [designer's call]:** `playing` while a service is in front, `paused` while the home screen
  is, with "Mac Media Center" as the title. So the MMC is the Now Playing app from its first start. While WebKit plays
  media in a surface, WebKit may take over as the page's own Now Playing session; then the keys reach the page
  directly, which is what they are for. Phase 0 checks this (§9.4).

## A game controller [designer's call]

Any controller with the extended gamepad profile (two sticks, a D-pad, four face buttons, shoulders and triggers):

| Control | Remote key | How |
|---|---|---|
| D-pad, left stick | `DPAD_UP`, `DPAD_DOWN`, `DPAD_LEFT`, `DPAD_RIGHT` | held: the router repeats it |
| A (Cross) | `DPAD_CENTER` | one press |
| B (Circle) | `BACK` | one press |
| X (Square) | `DPAD_CENTER`, as a long press | over a service it turns pointer mode on or off; on the home screen it opens the focused tile's menu where the tile has one (home feed part 2, F11); on the pairing prompt it does nothing; elsewhere it is OK |
| Y (Triangle) | `MENU`, as a long press | over a service it opens the on-screen keyboard; elsewhere it is MENU |
| Menu (≡, Options) | `MENU` | one press |
| View (⧉, Share) | `PLAY_PAUSE` | one press |
| Home (logo) | `HOME` | one press |
| Left and right shoulder | `REWIND`, `FAST_FORWARD` | one press |
| Left and right trigger | `VOLUME_DOWN`, `VOLUME_UP` | held: the router repeats it |

- **The left stick** counts as pushed in one direction when it is past half way, along whichever axis is further
  out, and as let go when it comes back inside 30 %. So it does not flicker at the edge.
- **A press is sent once:** a button that reports itself pressed again without being let go sends nothing more.
- **The Home button:** the Mac app asks macOS to leave it to the app, so that it does not open the system's game
  overlay.
- Input is read while the MMC is the active app (Out, above).

## mmc-sim

- `{"command":"controller","button":"a","pressed":true}` presses a controller button, and `"pressed":false` lets it
  go; buttons are `a`, `b`, `x`, `y`, `menu`, `view`, `home`, `leftShoulder`, `rightShoulder`, `leftTrigger`,
  `rightTrigger`, `up`, `down`, `left`, `right`.
- `{"command":"controller","stick":{"x":0,"y":1}}` moves the left stick, up being positive.
- `{"command":"media","action":"togglePlayPause"}` sends a media key: `play`, `pause`, `togglePlayPause`, `stop`,
  `nextTrack`, `previousTrack`, `seekForward`, `seekBackward`.
- The keys they make go through the input router as Home Control's do, and print what those print.

## Tests

- **Swift, on Linux:**
  - every controller button's keys, holds and long presses, and a repeated press that sends nothing;
  - the stick: each direction, the dominant axis, the 50 % and 30 % thresholds, and a turn from one direction to
    another;
  - each media command's key;
  - the Menu key on the Mac's keyboard;
  - `mmc-sim`'s `controller` and `media` commands, read strictly.
- **Playwright, WebKit:** a controller's D-pad moves the focus on the home page and A opens a tile; a media key reaches
  a service in front; a controller answers the pairing prompt.
- **Swift, on CI's macOS job:**
  - a controller made in software (`GCController.withExtendedGamepad()`) feeds the router when its buttons and D-pad
    change;
  - the media keys' handlers are registered, each on its Now Playing command in the table above, which `start()`
    enables, and the MMC is the Now Playing app; after `stop()`, `MediaKeys` keeps none. MediaPlayer cannot list a
    command's handlers, so the tests read `MediaKeys`' own list: that MediaPlayer calls these handlers shows only by
    hand (check 2), and that `stop()` takes them off it does not show;
  - the handlers `MediaKeys` builds and keeps, called as MediaPlayer calls them: each answers `.success` and sends
    its key; a play/pause reaches the router on the main thread, also when its handler is called from another queue
    (off it, `MainActor.assumeIsolated` would stop the test process); keys pressed in a row reach it in order; a seek
    sends its key when it begins and nothing when it ends, with other keys pressed in between.

  MediaPlayer makes its events itself: their `init()` raises an exception, which would end the test process. The
  tests allocate them without `init()` and override a seek's `type` for its end; a handler reads nothing else
  **[owner, 2026-12-13]**.

## Checked by hand on a Mac

1. A keyboard-class Bluetooth remote moves the focus, opens a tile, answers the pairing prompt and goes Back with Esc.
2. Its play/pause key pauses and plays YouTube, on the home screen it does not open Music, and next and previous reach
   the service.
3. Its power key: what macOS does with it, and whether Home Control can still reach the Mac afterwards.
4. Its volume keys change the volume on speakers; on HDMI macOS says it cannot.
5. An Xbox or PlayStation controller drives the home screen, pointer mode and the on-screen keyboard, and its Home
   button goes home without opening the system's overlay.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| L1 | The contextual Menu key is MENU, a short press each time; the remote's other keys are the Mac's own keys, as before |
| L2 | Media keys come through `MPRemoteCommandCenter`, each as a short press of its remote key |
| L3 | The MMC sets its playback state from its first start: `playing` over a service, `paused` at home |
| L4 | The controller's mapping in the table above, with X and Y as long presses of OK and MENU |
| L5 | The left stick presses at 50 % along its dominant axis and lets go inside 30 % |
| L6 | No permission: the remote's own power, volume, Home and Back keys stay with macOS |
| L7 | The macOS job calls the handlers `MediaKeys` keeps with MediaPlayer's event classes, allocated without `init()` **[owner, 2026-12-13]** |

## Open questions for the owner

1. **Input Monitoring.** With it, the MMC could read the remote's Home, Back and power keys itself (IOHIDManager), and
   keep the power key from putting the Mac to sleep. It is a one-time grant during setup, with the keyboard attached
   (§17). Worth asking for?
2. **The power key.** If the hand check shows that it sleeps the Mac, should setup recommend a remote without one, or
   should the MMC ask for Input Monitoring after all?
3. **The controller's mapping, and a long press on the remote.** X for pointer mode and Y for the keyboard, the
   triggers for the volume: right for the players you have in mind? And should a held Return or Menu key on the
   remote become a long press after macOS's key repeat delay, so that the remote alone reaches pointer mode and the
   keyboard?
