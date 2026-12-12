# The Settings screen and the on-screen keyboard (Phase 1)

**Status:** proposed, and built in the same draft pull request, for the owner to review.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it) and on
[the home screen](2026-12-09-home-screen-design.md), whose bridge, focus engine, key mapping, theme and tests this
extends. Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else
marked **[designer's call]** may still be changed.

## Why now

There is still no Mac, so the macOS app waits. Two more parts of Phase 1 live in the web UI and can be built and tested
on Linux the way the home screen was: the Settings screen (§9.9, D12, D20) and the on-screen keyboard (D17, §9.4).

## Goals

- A Settings screen on the TV, reached from the Settings tile, that works with up, down, left, right, OK, Back and Home
  alone, in English and German, inside the TV-safe area.
- The settings that have something behind them today: Home Control's pairing (status, address, unpair), the language,
  turning the screen off when idle, and About.
- An on-screen keyboard driven by the D-pad, with English and German layouts and a row for `@`, `.com` and the like,
  that types into whatever surface is in front.
- The same bridge for both hosts (the Mac app later, `mmc-sim` now), the same tests (Swift, Node, Playwright WebKit),
  the same CI job.

## Scope

**In:**
- The Settings screen, replacing the home screen's placeholder panel:
  - Home Control: the connection status, this Mac's address, "Unpair Home Control" with a confirmation, or "How to
    pair" when nothing is paired;
  - Language: English or Deutsch;
  - Display and power: turn the screen off when idle (Never, 15 min, 30 min, 1 h, 2 h);
  - About: the MMC's version, the protocol version and the certificate fingerprint.
- The page tells the host when Settings opens and closes, so that `currentApp` becomes `settings` (§9.5).
- The on-screen keyboard in a new overlay page, `overlay.html`, which the Mac app will keep above every surface (§9.2).
- `mmc-sim`:
  - it applies what the page asks for;
  - a `keyboard` command opens the keyboard, as the input router's `keyboard` command or a helper's focused text
    field will in the Mac app;
  - it prints what the keyboard types, never a secret field's characters.

**Out:**
- **Per-service settings** (engine choice and sign-in status, §9.9, D6, D20). The engines are decided by Phase 0, and
  sign-in status needs the service surfaces.
- **Jellyfin settings** (Phase 2).
- **Updates** (§9.10: the updater does not exist yet).
- **The first-run wizard** (§17).
- **How the keyboard opens and types in the Mac app.** That is opening it by itself on a focused text field (needs
  helpers, D18), the `keyboard` command's key, and the native key events that type into a surface. All of it is Mac
  app work.
- **Phone typing through Home Control** (§14.7).
- **A movable text caret.**
- **Keeping settings across restarts of `mmc-sim`.** The Mac app keeps them; `mmc-sim` forgets them at exit.
- **Any change to Home Control or to protocol v1.**

## File layout

New and changed files only:

```
Sources/MMCHome/
  HomeState.swift                  + version, fingerprint, idleOff, keyboard
  HomeBridge.swift                 + the new page messages
  Resources/ui/
    index.html                     + the Settings screen's container and its confirmation dialog
    overlay.html                   new: the overlay page (transparent), which holds the keyboard
    css/home.css                   + Settings
    css/overlay.css                new: the keyboard
    js/settings.js                 new, pure: Settings' rows and what each item does
    js/keyboard.js                 new, pure: layouts, navigation, what a key press does
    js/keyboard-view.js            new: draws the keyboard (textContent only)
    js/overlay.js                  new: the overlay page's controller
    js/main.js, js/render.js       + Settings, the dialog, screen reports
    js/model.js                    + the new state fields, read tolerantly
    js/strings/en.js, de.js        + every new string
Sources/mmc-sim/                   + page message handling, the `keyboard` command, new lines
Tests/HomeUI/unit/                 + settings and keyboard tests
Tests/HomeUI/browser/              + Settings and keyboard specs
```

## The bridge, extended

The home screen's bridge stays as it is: one `state` message down, small messages up. The page still holds no secrets
and no links. Everything new is additive, so the bridge's version stays 1.

### Host → page: `state` gains four fields

| Field | Meaning |
|---|---|
| `version` | The MMC's version, for About. |
| `fingerprint` | The SHA-256 of the MMC's TLS certificate, 64 hex characters, for About. Optional. It is public: Home Control pins it (§15), and it is what a user would compare. |
| `idleOff` | Minutes of idle time before the screen turns off: `0` (never), `15`, `30`, `60` or `120`. |
| `keyboard` | `null`, or `{"label": "Email" \| null, "secret": false}` while the on-screen keyboard is open. `label` names the field being typed into (at most 64 characters). `secret` is true for a password field. |

### Page → host: five new messages

| Message | From | When | What the host does |
|---|---|---|---|
| `{"type":"screen","screen":"settings"}`, `…"home"` | home | Settings opens or closes | Sets `currentApp` to `settings` or `home` and reports it to Home Control (§9.5) |
| `{"type":"setLanguage","language":"de"}` | home | A language is chosen in Settings | Keeps it and sends the new state |
| `{"type":"setIdleOff","minutes":30}` | home | An idle choice is made in Settings | Keeps it, applies it (Mac app: §9.7), sends the new state |
| `{"type":"unpair"}` | home | Unpair is confirmed in Settings | Forgets every pairing and closes the control connection (`ControlHub.unpairAll`, as `mmc-sim`'s `unpair` command does) |
| `{"type":"keyboard","action":"insert","text":"a"}`, `…"delete"`, `…"enter"`, `…"close"` | overlay | A key on the keyboard | Types into the front surface (Mac app: native key events, §9.4); `close` closes the keyboard |

- The host checks every message. It ignores a message whose values are outside their sets, and an `insert` whose text
  is empty, longer than 16 characters or holds a control character.
- **Least privilege in the Mac app [designer's call]:** the home web view and the overlay web view get different
  message handlers, `mmcHome` and `mmcOverlay`. The host accepts the `keyboard` message only from the overlay and the
  other messages only from the home page. Service surfaces get neither handler (§15). In `mmc-sim` both pages share
  one loopback origin and one message endpoint.
- **Typing is per key [designer's call]:** each key is sent as it is pressed, so a search field that reacts while
  typing works. The keyboard also echoes what was typed since it opened, for when the field is hidden behind it.

## The Settings screen

### What it shows

| Section | Contents | Focusable |
|---|---|---|
| Home Control | Status: "Connected", "Not reachable", "Connecting…" or "Not paired" (the home screen's link view, with the same grace). "This Mac's address: …" when known. | "Unpair Home Control" when paired; "How to pair" when not |
| Language | "English", "Deutsch", each in its own language | Both, as a row of choices |
| Display and power | "Turn off the screen when idle", and a line that playing video never counts as idle | "Never", "15 min", "30 min", "1 hour", "2 hours", as a row of choices |
| About | "Mac Media Center 0.1.0", "Protocol version 1", and the certificate fingerprint in groups of four | Nothing |

- **Choices** show the current value with a check mark and the selected style. OK on a choice sends it. The check mark
  moves when the host's new state arrives, so the screen always shows what the host has, not what the page hoped.
- **Unpair** asks first: "Unpair Home Control?", then "Home Control stops controlling this Mac until you pair it again
  from its Setup.", with "Cancel" and "Unpair". **Focus starts on Cancel [designer's call]**, so a second OK by mistake
  does nothing harmful. Back is Cancel.
- After unpairing, the state comes back with `paired: false`, so the button becomes "How to pair" in the same place.
  Focus stays on that row, by the focus engine's rule for a vanished item.

### How it works

- Settings is a full-screen layer over the home screen, in the same canvas, safe area and theme. Its title is
  "Settings". The sections are stacked and fit on one screen at 1080p, so nothing scrolls.
- **Focus** uses the home screen's focus engine (`focus.js`). The rows are: the Home Control button, the language
  choices and the idle choices. Up and down move between rows, left and right along a row, with no wrap-around.
  Entering a choice row the first time focuses its current value. Focus starts on the first row and never moves by
  itself.
- **Back** closes the topmost layer: the dialog, then the pairing help, then Settings, after which focus is back on the
  Settings tile, unless the Mac was paired while Settings was open: then it is on the start, which it followed
  underneath (the home screen's H6, **[designer's call, pending the owner, 2026-12-11]**). **Home** closes every layer
  and moves focus to the start of the home screen.
- The page sends `screen: settings` when Settings opens and `screen: home` when it closes, by Back or Home.

## The on-screen keyboard

### Where it lives

The keyboard must type into service websites, so it cannot be part of the home page, which sits behind the services.
**[designer's call]** It lives in `overlay.html`, a second page of the same bundle. In the Mac app, a transparent
WKWebView above all surfaces shows that page (§9.2's overlay layer: later also toasts, the pairing prompt and the volume
indicator). It has its own bridge handler, `mmcOverlay`. The input router sends key events to it while the keyboard is
open (§9.4), and the overlay draws nothing when the keyboard is closed. `overlay.html` uses the home page's theme,
strings, key mapping and bridge code, and the same Content Security Policy.

### Layouts

Each layout is a grid of keys whose widths are in units. Every row of a layout has the same total width, so the keys
line up:

- **English (10 units):** `1`–`0`; `q`–`p`; `a`–`l` and `@`; Shift, `z`–`m`, Delete and Enter; then "?123", the
  layout switch, `.`, Space (3 units), `.com` and Done (2 units).
- **German (11 units):** `1`–`0` and `ß`; `q`–`p` with `z` in the QWERTZ place, and `ü`; `a`–`l`, `ö` and `ä`; Shift,
  `y`–`m`, `@`, Delete and Enter; then "?123", the layout switch, `.`, Space (4 units), `.de` and Done.
- **Symbols, English (10 units):** digits; `@ # $ € % & * - + =`; `! " ' : ; / ? , ( )`; `~ [ ] < > \ _ |`, Delete
  and Enter; then "ABC", the layout switch, `.`, Space, `.com` and Done.
- **Symbols, German (11 units):** digits and `§`; `@ # $ € % & * - + = /`; `! " ' : ; ? , ( ) { }`;
  `~ [ ] < > \ _ | ^`, Delete and Enter; then "ABC", the layout switch, `.`, Space, `.de` and Done.

The keyboard opens in the UI language's layout. The layout switch key, labelled with the other layout's code ("DE" or
"EN"), changes it.

### Keys

- **Arrows** move focus over the keys. Left and right go to the neighbouring key in the row, with no wrap-around. Up and
  down go to the key above or below the column where vertical movement started, so a wide Space key does not make
  focus drift. The first focus is `q`.
- **OK** presses the focused key:
  - a character inserts it;
  - Shift capitalises the next letter only, and pressing it again turns it off;
  - "?123" and "ABC" switch pages;
  - Delete deletes one character;
  - **Enter** sends `enter` (submits the field, for example a search) and closes the keyboard;
  - **Done** closes it;
  - `.com` and `.de` insert their text.
- **Back** closes the keyboard; what was typed stays typed. **Home** closes it too, and the Mac app also returns home.
- **A real keyboard** (attached for setup, §17) types directly. A printable character inserts itself; Backspace
  deletes. Enter still presses the focused key, because a keyboard-class remote sends Enter for OK.
- A held arrow repeats, as on the home screen. A held OK presses once.

### What it shows

At the bottom of the safe area: the field's label (or "Type"), the text typed since the keyboard opened with a caret,
and the keys. A secret field echoes dots, never characters. Keys are at least 4.5 rem high, labels at least 2 rem.
The ring is the home screen's focus ring.

## mmc-sim

- **Page messages:**

  | Message | What `mmc-sim` does | Line it prints |
  |---|---|---|
  | `screen` | Reports `currentApp` to Home Control, keeping the rest of the last `state` command | `{"event":"screen","screen":"settings"}` |
  | `setLanguage` | Changes the state | `{"event":"setting","language":"de"}` |
  | `setIdleOff` | Changes the state | `{"event":"setting","idleOff":30}` |
  | `unpair` | Unpairs through the hub, as the `unpair` command does | the hub's `unpaired` event |
  | `keyboard` | Prints what was typed: `"insert":"a"`, but `"insert":"•"` once for each character when the open field is secret; `"delete":true`, `"enter":true`; `"close":true`, which also closes the keyboard | `{"event":"keyboard",…}` |

- **New command:**

  ```json
  {"command":"keyboard","label":"Email","secret":false}
  {"command":"keyboard","open":false}
  ```

  The first opens the keyboard for a field, `label` and `secret` being optional. The second closes it.
- **The `homeScreen` line** gains `"overlay":"http://127.0.0.1:<port>/overlay.html"`.
- The certificate fingerprint and the version come from the running simulator. `idleOff` starts at 60.

## English and German

All new strings go into `en.js` and `de.js`, with the same keys and placeholders, using "du" as the home screen does.
The language names stay in their own language ("English", "Deutsch") in both.

## Tests

- **Swift:**
  - the new state fields, encoded as JSON trees;
  - every new page message and its bounds, including control characters and length in `insert`;
  - `mmc-sim`'s handling of each message, with a real hub: unpair through the page, `currentApp` reported, a secret
    field's characters never printed;
  - the `keyboard` command and the new lines.
- **Node:**
  - Settings' rows for each state and the initial focus on a choice;
  - the keyboard model: layouts of equal row widths, navigation and its sticky column, shift, pages, layout switch, each
    key's effect, the secret echo;
  - string parity.
- **Playwright, WebKit:**
  - opening Settings from its tile, and Back and Home out of it;
  - language and idle choices, round-tripped through `mmc-sim`;
  - unpairing with Cancel first, then Unpair, and the home screen showing the pair card;
  - the screen report;
  - focus that never moves by itself in Settings;
  - typing with the D-pad (letters, shift, symbols, `.com`, the German layout's `ü`, Delete, Enter, Done) and with a
    real keyboard;
  - a secret field showing dots and `mmc-sim` printing no characters;
  - German throughout;
  - the layout at 1920×1080 and 3840×2160: safe area, type sizes, focus ring;
  - screenshots of each new look.
- **CI:** the existing `home-ui` job runs the new tests with no change.

## Out of scope (recap)

Per-service and Jellyfin settings, updates, the first-run wizard, the Mac app's side of the keyboard (opening it by
itself on a focused field, its key, native typing), phone typing, a movable caret, keeping settings in `mmc-sim`, and
any change to Home Control or protocol v1.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| S1 | Settings shows only what has something behind it now; per-service, Jellyfin and update settings come with their features |
| S2 | Settings is a full-screen layer of the home page with the home screen's focus engine; Back closes one layer, Home all |
| S3 | Choices show the host's value: the check mark moves when the new state arrives |
| S4 | Unpair needs a confirmation whose focus starts on Cancel |
| S5 | The page reports Settings as a screen, so `currentApp` is `settings` while it is open |
| S6 | The keyboard lives in a separate overlay page and web view, with its own bridge handler |
| S7 | The keyboard types each key at once; it echoes the session's text, as dots for a secret field |
| S8 | English QWERTY and German QWERTZ layouts plus a symbols page; `.com` on the English layout, `.de` on the German one |
| S9 | Enter submits and closes; Done and Back close |

## Open questions for the owner

1. **Idle choices.** Never, 15 min, 30 min, 1 hour or 2 hours, with 1 hour as the default. Phase 0 item 6 still has to
   show whether display sleep alone turns the TV off. Keep the option now, or hide it until then?
2. **Typing per key or at Done.** Per key suits search fields that react while typing. Sending the text only at Done
   would let the user correct it before a page sees it. Keep per key?
3. **`.de` on the German layout.** German email addresses often end in `.de` (web.de, gmx.de), but many end in `.com`.
   Offer both keys on the German layout?
4. **Unpair safety.** Is one confirmation, with focus on Cancel, enough, or should Unpair also need OK held for a
   moment?
5. **The certificate fingerprint in About.** Useful for checking which Mac Home Control pinned, but long. Keep it?
