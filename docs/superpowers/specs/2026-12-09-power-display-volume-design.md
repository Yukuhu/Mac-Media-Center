# Power, display and volume: the remote's native keys on the Mac (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 11. Its open questions for the owner are still open. W12
and W13 came later, with [their own design](2026-12-14-jellyfin-wake-and-reload-design.md), and W14 with them.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the input router](2026-12-09-input-router-design.md), [Settings](2026-12-09-settings-and-keyboard-design.md) and
[the Mac app shell](2026-12-09-mac-app-shell-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

The input router already sends Home Control's POWER, WAKEUP, VOLUME_UP, VOLUME_DOWN and VOLUME_MUTE to native code,
but the Mac app only logs them, and the idle time chosen in Settings is kept but never applied. §9.6 and §9.7 say what
they do: POWER puts the display to sleep and wakes it, the Mac stays awake so that Home Control can still reach it,
and the volume keys act on the Mac.

## Goals

- POWER turns the screen off (display sleep) and on again; WAKEUP turns it on. Home Control's `state` says `power`
  `off` or `on`, as protocol v1 already allows.
- The Mac stays awake while the screen is off, so that Home Control can still reach it.
- The screen turns off by itself after the idle time chosen in Settings, never while a video plays.
- The screen turning on or off for another reason (the Mac's own keyboard or mouse, macOS) changes what Home Control
  is told.
- VOLUME_UP, VOLUME_DOWN and VOLUME_MUTE change the Mac's output volume where macOS can (built-in, USB or Bluetooth
  speakers). The overlay shows the level for a moment; on HDMI it says that the TV sets the volume.

## Scope

**In:**
- Power, display and idle logic in `HomeHost`, portable and tested on Linux.
- Volume steps and the overlay's volume indicator.
- The Mac app: display sleep and wake, the power assertions, whether a video plays, and the output volume.
- `mmc-sim` lines for the display and the volume.
- Tests, docs.

**Out:**
- **In-page volume** (the media element's volume, §9.6). It needs a script in the service's page, and scripts wait
  for the terms-of-use review (D18), as the navigation helpers do. Until then the volume keys act on the Mac's output
  only.
- **Volume and power through another device** (§14.6): Home Control's side, Phase 4.
- **Turning the TV off through its own Home Control adapter** when display sleep alone does not (§9.7). Phase 0
  item 6 has to show whether it is needed.
- **Wake-on-LAN:** v1 does not declare it (§9.7).
- **The local remote's own power and volume keys:** the next Phase 1 item, the local remote and media keys (D16).

## The screen: on and off

The host keeps whether the screen is on. It starts on.

| Key | Screen on | Screen off |
|---|---|---|
| POWER | turns it off | turns it on |
| WAKEUP | nothing | turns it on |
| VOLUME_UP, VOLUME_DOWN, VOLUME_MUTE | change the volume | change the volume; the screen stays off |
| any other key | as before | turns the screen on and does nothing else **[designer's call]** |

- **Off:** Home Control is told `power: off` at once, then the surface in front pauses, as when Home leaves it, then
  the platform puts the display to sleep. With HDMI-CEC the TV should follow (Phase 0 item 6).
  - The surface pauses however the screen turns off: POWER, the idle time, or the display sleeping for another reason
    **[owner, 2026-12-14]**. Nothing plays unseen, a resume point stays where the viewer left, and Home Control hears
    "paused" ([design](2026-12-14-jellyfin-wake-and-reload-design.md)).
  - What starts by itself while the screen is off, such as a service's next video, pauses again within a second or so;
    a start in Jellyfin turns the screen on instead (below).
  - Turning the screen on again starts nothing.
- **On:** the platform wakes the display, then Home Control is told `power: on`.
- **Any other key while off** turns the screen on and does nothing else, as a TV box in standby does. Nothing happens
  on a page the viewer cannot see. The keys of the Mac's own keyboard count too: macOS wakes the display for them
  itself, and the key is not acted on either.
- **The platform tells the host** when the display sleeps or wakes for any other reason, and the host tells Home
  Control. Only a change is reported.
- **Playback starting in Jellyfin turns the screen on**, in front or hidden
  ([Jellyfin, part 3](2026-12-10-jellyfin-playback-design.md), J15 and J19).
- **A pairing prompt turns the screen on [designer's call]:** whoever adds the Mac in Home Control has to see it.
  **Only a prompt that opens on the TV does [owner, 2026-12-12]:** the prompter tells the
  host as it opens one, not the hub's announcement of the request, so a request it declines at once, as during its
  address's 30 s wait, shows nothing and leaves the screen off. So does pairing in `mmc-sim` answered by its simulated
  user (`--pairing accept` and the like), which shows no prompt on the TV
  ([pairing prompt](2026-12-09-pairing-prompt-design.md), P13).
- **A pairing prompt arms again once the screen is on [owner, 2026-12-12]:** with the
  screen off nobody sees a prompt, and over HDMI-CEC the TV lights up some seconds after the Mac wakes the display,
  which the Mac cannot see. So when the screen turns on with a prompt open (by its own wake, by any key, or by the
  display waking by itself), the prompt takes no OK for 5 s on the page and no Allow for 4.5 s on the host
  ([pairing prompt](2026-12-09-pairing-prompt-design.md), P10). The arm starts before the host counts the screen as
  on, so the key that turned it on, and every key after it, finds the prompt armed: an OK pressed to turn the TV on
  never pairs a stranger.
- **The Mac's screens change [owner, 2026-12-12]:** a TV switched off and on with its
  own remote leaves the host's screen on throughout. Where the TV drops its link while off, the Mac sees its screens
  change when it comes back, and the platform tells the host, which gives an open pairing prompt the same longer arm
  ([pairing prompt](2026-12-09-pairing-prompt-design.md), P12). A TV that keeps its link while off shows the Mac
  nothing, and a prompt that opened meanwhile has no arm left when the picture comes back.

## Idle [designer's call]

- **Idle** means no key from Home Control or the Mac's keyboard for the idle time chosen in Settings (15 minutes to
  2 hours, or never), with the screen on.
- When the time is up, the host asks the platform whether a video plays in the surface in front. If one does, the host
  waits another full idle time; if not, the screen turns off as with POWER. Settings already says that playing video
  never counts as idle.
- **A page that has not said within 2 s whether it plays counts as not playing [designer's call, W14].** A page that
  hangs would otherwise never answer: the screen would not turn off, and POWER, the volume keys and a pairing prompt
  would wait behind the question for good. The same limit holds for now playing's reading once a second, and for an
  update that waits until nothing plays. A key pressed while the page is asked still keeps the screen on.
  - The price: a page whose script is busy for more than those 2 s, just as the idle time ends, counts as not playing
    too, though its film can play on meanwhile. The screen then turns off and the film pauses. A key turns the screen on
    again, with the film still paused. (Read in the code, not seen on a Mac.)
- A key, the screen turning on, or a new idle time chosen in Settings starts the count again. With "never", nothing
  counts.
- **The Mac app keeps macOS from turning the display off by itself** while the screen is on: it holds an assertion
  against idle display sleep, so that the idle time in Settings is the one that counts. It lets go of it while the
  screen is off. It holds an assertion against idle system sleep for as long as it runs, so the Mac stays reachable
  (§9.7, "Prevent automatic sleeping when the display is off").
- **The display's assertion follows the display, however it turns on or off [builder]:** by POWER, WAKEUP or the idle
  time, by the Mac's own keyboard or mouse, or by anything else macOS reports as the display sleeping or waking.
  Whether a TV can wake the Mac's display over HDMI-CEC is not known (Phase 0 item 6). The Mac app takes the assertion
  again as the display wakes, and lets go of it as the display sleeps. An app that starts with the display asleep, as
  an update's new app can, holds only the system's assertion until the display wakes.

## Volume [designer's call]

- The platform reads and sets the output's volume as a level from 0 to 1 and a mute switch, or says that it cannot:
  macOS cannot change the volume of an HDMI or DisplayPort output (§6.5).
- **Steps** are 1/16, as macOS's own volume keys step; a held key repeats, as the router repeats it. Up and down also
  unmute, as on macOS. MUTE switches mute on or off.
- **The indicator:** the overlay shows the level as a bar, or "Muted", for 2 seconds after the last change. On an
  output the Mac cannot change, it says "The TV sets the volume" ("Die Lautstärke regelt der Fernseher"). It takes no
  keys and sits in the top right corner, beside the toasts.
- The indicator is a one-shot message to the overlay, like a toast, not part of the state:
  `{"type":"volume","level":0.5625,"muted":false}` or `{"type":"volume","fixed":true}`. The level is rounded to 4
  places.
- **The Mac app** uses Core Audio: the default output device's main volume and its mute, where it has them.

## mmc-sim

- It prints each native command as before (`{"event":"command","command":"power"}`).
- POWER and WAKEUP also print what the display does: `{"event":"display","action":"sleep"}` or `"wake"`. With a
  surface in front, `{"event":"pause","surface":"youtube"}` comes before `sleep`, and again when that surface plays
  while the screen is off, unless it is Jellyfin's.
- The volume keys print the indicator's message: `{"event":"volume","level":0.5625,"muted":false}`. The simulator
  plays an output at 0.5. With `--fixed-volume` it plays one it cannot change, as on HDMI, and prints
  `{"event":"volume","fixed":true}`.
- Nothing plays in the simulator, so the idle time counts down as on the home screen.

## Tests

- **Swift, on Linux:**
  - POWER turns the screen off and on, and WAKEUP on, each time telling Home Control;
  - the screen turning off, by POWER, the idle time or the display itself, pauses the surface in front once, before the
    display sleeps, and nothing with the home screen or an app handed over to in front;
  - a surface that starts to play while the screen is off is paused again, unless it is Jellyfin's;
  - while the screen is off, another key turns it on and reaches no page, and the volume keys leave it off;
  - a display change from the platform is reported to Home Control once;
  - the idle time turns the screen off, a key starts the count again, also while the page is asked whether a video
    plays, a playing video defers it, "never" never does, and a new idle time restarts it;
  - a question to a page is given up after its limit, and an answer that comes later is dropped;
  - a pairing prompt turns the screen on, and a request declined without one, within its address's wait, leaves it
    off;
  - a prompt that turned the screen on, one that an OK turned the screen on for (the OK reaching no page), one open as
    the display woke by itself, and one open as the screens changed take no Allow for 4.5 s;
  - the volume steps: up, down, clamping at 0 and 1, unmuting, mute, and an output the Mac cannot change;
  - `mmc-sim`'s display, pause and volume lines.
- **Node:** the overlay reads the volume message and ignores a malformed one.
- **Playwright, WebKit:** VOLUME_UP from Home Control shows the level on the overlay; with `--fixed-volume` the
  indicator says the TV sets the volume; the indicator goes after 2 seconds; POWER over a service pauses it before the
  display sleeps.
- **Swift, on CI's macOS job:** the power assertions are taken and let go; the display's assertion is taken again as
  the display wakes by itself and let go as it sleeps, with the notifications posted as macOS posts them; an app that
  starts with the display asleep holds only the system's; the output volume reads as nothing or as a level from 0 to
  1; a fresh surface plays nothing; only the surface in front is paused. Putting the display to sleep is never run on
  CI.

## Checked by hand on a Mac

1. POWER on Home Control turns the screen off, and over HDMI-CEC the TV too (Phase 0 item 6). POWER again turns both
   on, and the TV switches to the Mac's input. Home Control shows the power state each time.
2. With 15 minutes chosen, the screen turns off after 15 minutes on the home screen, but not while a YouTube video
   plays.
3. While the screen is off, OK on Home Control or a key on the Mac's keyboard turns it on, and the home screen does
   not move.
4. With the screen off for an hour, Home Control still reaches the Mac.
5. On USB or Bluetooth speakers the volume keys change the volume and the indicator shows it; on HDMI the indicator
   says the TV sets the volume.
6. Neither the screen saver nor macOS's own display sleep starts while the screen is on.
7. With macOS's own display sleep set shorter than the idle time in Settings (2 minutes against 15, say), turn the
   screen off with POWER and on again with the Mac's own keyboard or mouse: the screen stays on past macOS's 2
   minutes, until the 15. The same once the screen is on again after an update installed while it was off.
   `pmset -g assertions` lists Mac Media Center's PreventUserIdleDisplaySleep while the screen is on, and not while it
   is off.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| W1 | Off is display sleep, and since W12 a pause before it; Home Control hears `off` first, `on` after the display woke |
| W2 | While the screen is off, any key but the volume keys turns it on and does nothing else |
| W3 | The platform reports display changes it did not cause; the host reports only changes |
| W4 | Idle is no key for Settings' idle time; a playing video defers it by a full idle time |
| W5 | The Mac app holds an assertion against idle display sleep while the screen is on, and one against idle system sleep while it runs |
| W6 | A pairing prompt turns the screen on |
| W7 | The volume keys act on the Mac's output in steps of 1/16, with an indicator; on HDMI the indicator says the TV sets the volume |
| W8 | In-page volume waits for the terms-of-use review (D18) |
| W9 | A pairing prompt open as the screen turns on takes no OK for 5 s, and no Allow on the host for 4.5 s **[owner, 2026-12-12]** |
| W10 | So does one open as the Mac's screens change, as when a TV that drops its link while off is turned on with its own remote **[owner, 2026-12-12]** |
| W11 | Only a prompt that opens on the TV turns the screen on: a request declined without one, as during its address's wait, leaves it off **[owner, 2026-12-12]** |
| W12 | The screen turning off pauses the surface in front, however it turns off ([design](2026-12-14-jellyfin-wake-and-reload-design.md)) **[owner, 2026-12-14]** |
| W13 | A surface in front that starts to play while the screen is off pauses again; Jellyfin's turns the screen on instead ([design](2026-12-14-jellyfin-wake-and-reload-design.md)) |
| W14 | A page that has not said within 2 s whether it plays counts as not playing: one that hangs holds up neither the screen nor the keys. One that plays, but is too busy to say so as the idle time ends, is paused and the screen turns off |

## Open questions for the owner

1. **Keys while the screen is off.** Any key turns it on (chosen), or only POWER and WAKEUP?
2. **Volume on HDMI.** Until Home Control can send the volume to the TV (§14.6), should the volume keys show "The TV
   sets the volume", or do nothing at all?
3. **Keeping the Mac awake.** The Mac app keeps it from sleeping for as long as it runs, so that Home Control can
   always reach it. Is that right, or should the Mac sleep after some hours with the screen off?
