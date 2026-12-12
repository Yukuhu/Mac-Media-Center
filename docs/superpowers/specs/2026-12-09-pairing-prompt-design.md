# The pairing prompt on the TV (Phase 1)

**Status:** proposed, and built in the same draft pull request, for the owner to review.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the home screen](2026-12-09-home-screen-design.md) and on [Settings and the keyboard](2026-12-09-settings-and-keyboard-design.md),
whose bridge, overlay page and tests this extends. Points only the owner can settle are listed at the end, under "Open
questions for the owner"; everything else marked **[designer's call]** may still be changed.

## Why now

Pairing is how a household starts (§9.3, §17 step 5): Home Control connects, the TV asks "Allow Home Control at
<IP>?", and OK on the remote answers. Until now `mmc-sim` answered every prompt itself (`--pairing accept`), and the
home screen's pairing help told the user to press OK on a prompt that did not exist. The overlay page that holds the
keyboard is where the prompt belongs (§9.2), and it can be built and tested on Linux like the rest of the TV's UI.

## Goals

- The full-screen pairing prompt in the overlay, above every surface, answered with the remote: who asks (always the
  requester's address, §9.3), the name Home Control will use for this Mac, how long the prompt stays, Allow and Don't
  allow.
- The prompt's logic as portable Swift that the Mac app reuses as it is: a `PairingPrompter` that shows the prompt
  through the bridge, waits for the answer, times out, withdraws when Home Control gives up, and rate-limits repeated
  prompts (§9.3; the protocol README leaves rate-limiting to the Mac app).
- Short toasts for the outcome: paired, or pairing failed. A failed pairing was invisible on the Mac (the plan 1b
  carry-over's first item); the hub now reports it.
- `mmc-sim --pairing tv`, where the TV answers; tested end to end in WebKit with a real wss client.

## Scope

**In:**
- `ControlEvent.pairingFailed(host:)` when the store cannot keep a new pairing.
- `TVPairingPrompter` in `MMCHome`.
- The bridge's prompt state, the page's answer, and one-shot toast messages.
- The prompt and toasts in `overlay.html`.
- `mmc-sim --pairing tv`, and tests.

**Out:**
- Pairing during first-run setup (§17); the wizard itself is later.
- Showing the prompt on the home page: it lives in the overlay only.
- Other toasts (Home Control's play reasons come with the feed in Phase 3).
- Any change to protocol v1's wire format or to Home Control: the prompt answers through the existing
  `PairingPrompter` and `rejected` reasons.

## The prompter

`TVPairingPrompter` (in `MMCHome`, portable) implements `PairingPrompter`:

- **`approve(host:deviceName:)`** shows the prompt by putting it into the home state's `prompt`, with a new `id`, and
  waits. It returns:
  - `.accept` or `.decline` when the page answers that `id`;
  - `.timedOut` when the prompt's time runs out (the host's prompt timeout: `--prompt-timeout` in `mmc-sim`, 60 s by
    default);
  - at once when the hub cancels it because Home Control gave up. The hub then ignores the answer.

  In every case the prompt leaves the state.
- **The host hears of each prompt that opens [designer's call, pending the owner, 2026-12-12]** (P13): the host
  installs a hook (`whenOpened`), which `approve` calls in the same step as it puts the prompt into the state, before
  any key or page can see it, and for nothing else. The hub announces every request without a key (`promptShown`) as
  it starts the prompter's task, before the prompter decides, so the announcement cannot tell a prompt from a request
  declined at once. What the host does for a prompt that opens is under P11 below.
- **`answer(id:accept:)`** takes the page's answer. An answer to any other `id` (a prompt already over) is ignored.
- **Arm time [owner, 2026-12-12]:** an Allow that comes less than `armTime` after
  `approve` put the prompt into the state is no answer: the prompt stays open, no wait starts, and the prompt still
  waits for its answer. Don't allow is taken at any time. `armTime` is an init parameter, 500 ms by default
  (`TVPairingPrompter.defaultArmTime`), measured on the prompter's `now`. It is shorter than the page's second on
  purpose: the page shows the prompt a little after the host puts it into the state, so an Allow the page took is
  never too early here. The check is for a page that answers sooner. `isArming(id)` tells the host's message handler
  the same, so that an Allow kept out is not reported as an answer either (no `promptAnswer` line in `mmc-sim`).
- **Arm again once the prompt can be seen [designer's call, pending the owner, 2026-12-12]** (P10): the arm time
  protects only while someone can see the prompt. A prompt that opens behind an app handed over to
  ([Steam](2026-12-09-steam-handoff-design.md)), or while the screen is off, has its arm over long before anyone sees
  it, and an OK pressed to quit Steam's game or to turn the TV on would then answer it. So **`rearm(after:)`** starts
  the open prompt's arm again, measured on the prompter's `now`:
  - **`.handoffEnded`**, when the MMC is in front again: the usual arm, `armTime` here and a second on the page;
  - **`.fullScreenEnded`**, when a surface's player has left full screen (P11): the usual arm, as after a handoff;
  - **`.screenOn`**, when the screen turns on, the prompt's own wake and a display that wakes by itself included, and
    when the Mac's screens change (P12): a longer arm, `wakeArmTime` here, 4.5 s by default
    (`TVPairingPrompter.defaultWakeArmTime`), and **5 s on the page [designer's call, pending the owner,
    2026-12-12]**. Over HDMI-CEC the TV lights up some seconds after the Mac wakes the display, and the Mac cannot know
    when.

  The host's arm stays half a second shorter than the page's in each case, for the same reason as the first. In the
  same step the state's `prompt` gets the next `arm` and the page's `armMs` for it (the bridge, below). A re-arm never
  shortens an arm that runs: a handoff that ends a second after the screen turned on leaves the longer arm to its end,
  and `armMs` is what is left of it. The prompt's time and the page's countdown go on as they were. Without an open
  prompt nothing changes, and a prompt whose answer came already keeps it. One thing is kept even then: when the screen
  turned on. A prompt that opens less than `wakeArmTime` later has the rest of the longer arm, because the screen may
  have turned on just before, for a key or by itself, and the TV may still be lighting up. A prompt that turns the
  screen on itself opens first, and the screen's turning on starts its longer arm (P13).

  The host calls it where the prompt becomes visible, before any key can reach it: once the screen is off, every key
  only turns it on, and the arm starts again before the screen counts as on; during a handoff the router lets only Home
  through, which declines the prompt, and every change that ends a handoff (the platform's word, Home through the
  router, a surface or the home screen coming to the front) goes through one function, which starts the arm again
  before the handoff ends.
- **A prompt under a player in full screen [designer's call, pending the owner, 2026-12-12]** (P11): on macOS WebKit
  shows a surface's player in full screen in a window of its own, above the MMC's window and the overlay in it. A
  prompt that opens then cannot be seen, yet it takes every key, and the player, which no longer gets them, makes the
  viewer press OK again. So when a prompt opens with a player in full screen (the platform's `isFullScreen`), the host
  asks the platform to take it out (`leaveFullScreen`, as Back does, which returns once WebKit has put the page back,
  or after 3 s at most), and the state's `overlayCovered`, which the pages do not get, says the overlay is covered
  until then. Meanwhile the router lets no key but Home reach the prompt, as during a handoff, and Home declines it.
  Then the prompt's arm starts again (`.fullScreenEnded`), and only then does the router let keys reach it. A
  stranger's prompt therefore ends the viewer's full screen, as it wakes a screen that was off: whoever asks has to see
  it. Only a prompt that opens does either (P13): a request the prompter declines at once, as during its address's
  30 s wait, shows nothing, and leaves both a player in full screen and a screen that is off as they were. Without a
  player in full screen nothing else changes.
  Not covered: a player that goes full screen while a prompt is open. The remote's keys and clicks go to the prompt
  then, not to the player, and WebKit takes full screen only from a key or a click, so only the Mac's own mouse or
  keyboard could do it.
- **Out of reach until the host has looked [designer's call, pending the owner, 2026-12-12]** (P13): the host learns of
  a prompt from the prompter's hook, in the same step as the prompt opens, and sets `overlayCovered` in that step; its
  power task then asks the platform whether a player is in full screen. So no key but Home reaches a new prompt before
  the host knows whether one covers it. It knows at once unless its power task is busy (a volume key, or an earlier
  prompt's player still leaving full screen). With no player in full screen the prompt is then in reach, before the
  screen has woken if it was off (while it is off, keys only turn it on), with its arm as it was; with one, the screen
  turns on, the player leaves full screen and the arm starts again, as above. A look for a prompt that has gone since
  leaves a newer prompt covered until the host has looked for that one.
- **The Mac's screens change [designer's call, pending the owner, 2026-12-12]** (P12): a TV that drops its link while
  off, switched off and on with its own remote, comes back to the Mac only as a change of its screens
  (`NSApplication.didChangeScreenParametersNotification`), while the host counts the screen as on all along. So the
  host's `screensChanged()` starts an open prompt's longer arm, as when the screen turns on. Any change of the screens
  does, since a mode change also blanks the picture for a moment: one that hid nothing only holds OK back for 5 s, and
  never shortens an arm that runs. A TV that keeps its link while off shows the Mac nothing: a prompt that opens while
  it is off has its arm over, unseen, when the TV is turned on with its own remote, and the Mac cannot tell.
- **Rate limit [designer's call]:** after a prompt from an address is declined or times out, another request from that
  address within 30 s is declined at once, without a prompt. An accepted prompt starts no wait. With the hub's rule of
  one open prompt at a time, this keeps a device on the network from covering the TV with prompts.
- **Withdrawn prompts [owner, 2026-12-12]:** the hub withdraws a prompt when the
  connection that asked closes while it is open, so without a rule for it one address could ask, close and ask again
  at once, forever. A withdrawn prompt therefore starts the same 30 s wait when the same address already had a prompt
  withdrawn within the last 10 minutes. The first withdrawal starts no wait, so that someone who cancels in Home
  Control and tries again at once still gets a prompt; someone who cancels twice within 10 minutes is declined without
  a prompt for 30 s.
  - The 10 minutes are `withdrawalWindow`, an init parameter (`TVPairingPrompter.defaultWithdrawalWindow`), measured
    on the prompter's `now` from the address's last withdrawal to the moment the new one comes, not to when its prompt
    showed. A withdrawal exactly 10 minutes after the last counts as a first one.
  - Every withdrawal becomes the address's last, the ones that start a wait included, so a device that keeps doing it
    gets one prompt every 30 s at most.
  - An accepted prompt forgets the address's withdrawals. A decline or a timeout leaves them as they are and starts
    its wait as above.
  - Only a real withdrawal counts: the hub cancels a prompt only when its connection closes, and an answer or a
    timeout that came first is the prompt's outcome instead. The hub's rule of one prompt at a time is unchanged.
  - At every request the prompter drops the waits that are over and the withdrawals older than 10 minutes, so it keeps
    no address that stopped asking.
  - The limit is per address: a device that changes its address is not stopped by it (open question 2).
- The hub already allows one prompt at a time (`rejected {busy}` for a second), so the prompter holds at most one.

## The bridge, extended

Everything is additive; the bridge's version stays 1.

### Host → page

- `state` gains **`prompt`**: `null`, or
  `{"id": 3, "host": "10.0.0.7", "name": "Living Room Mac" | null, "timeout": 60, "arm": 0, "armMs": 1000}`.
  `name` is the `deviceName` from Home Control's `hello` (the name it will show for this Mac), cut to 64 characters.
  `timeout` is the prompt's whole time in seconds; the page counts down from when it first sees that `id`. `arm`
  counts the times the prompt's arm started again (P10), 0 at first, and `armMs` is how long the page takes no OK for
  from when it sees that `arm`. The page reads a missing or broken `arm` as 0, and a missing or broken `armMs` as its
  own second, so an older host's prompt arms once, as before. A broken `armMs` is one that is not a whole number from
  1 to 60 000 **[designer's call, pending the owner, 2026-12-12]**.
- A new one-shot message, **`{"type": "toast", "toast": "paired"}`** or `"pairingFailed"`, sent to the pages that are
  open when it happens and never kept in the state, so a page loaded later does not show an old toast. The host sends
  `paired` on the hub's `paired` event and `pairingFailed` on its new `pairingFailed` event.

### Page → host

| Message | From | What the host does |
|---|---|---|
| `{"type":"prompt","id":3,"answer":"accept"}` or `…"decline"` | overlay | `TVPairingPrompter.answer(id:accept:)`; the Mac app accepts it only from the overlay's handler |

## The overlay

- **The prompt** is a full-screen layer above the keyboard: a dimmed background and a card, inside the safe area.
  - The card reads "Allow Home Control?", then "Home Control at 10.0.0.7 wants to control this Mac.", then, when Home
    Control sent a name, "It will call this Mac “Living Room Mac”.".
  - A countdown reads "Closes in 45 s", redrawn each second.
  - The buttons are **Allow** and **Don't allow**. **Focus starts on Allow [designer's call]**, because the pairing
    help and §9.3 say "press OK". Left and right move between the buttons. OK answers, and a key held down answers
    once. Back and Home answer Don't allow.
  - **For its first second OK does nothing [owner, 2026-12-12]**, on either button, a
    long press included: any device on the network can raise a prompt, and an OK the viewer pressed for something
    else as it appeared must not pair a stranger. Left, right, Back and Home work at once. The second (`ARM_MS` in
    `prompt.js`) starts when the page first sees a prompt's `id`; a state push or the countdown's redraw for the same
    `id` does not start it again, and a new `id` does. Until then the buttons are dimmed, the focus ring with them; no
    text says so. A key held down answers only at its first press, so one held from within the second never answers
    when the second ends.
  - **The host says how long each arm is, and a new `arm` for the same `id` starts it again [designer's call, pending
    the owner, 2026-12-12]** (P10): the page takes no OK for the state's `armMs`, from when it sees a prompt's `id` or
    a new `arm` of it. `ARM_MS` is only the length for a host that sends no `armMs`. A new prompt's `armMs` is the
    second above (`TVPairingPrompter.pageArmTime`), but up to 5 s for one that opens just after the screen turned on,
    which has the rest of the longer arm. A new `arm` for the same `id` starts the arm again, as a new `id` does: the
    buttons are dimmed and OK does nothing until its end. The countdown, the focus and the prompt stay as they were.
    An answer the page sent just before keeps the keys as any answer does: the host takes a Don't allow, and closes
    the prompt; an Allow it kept out frees the keys a second later, and OK then waits for the new arm's end.
  - **A long press of OK never answers [owner, 2026-12-12].** Home Control sends a hold
    (`startLong`) only once the finger has been down a while, about half a second on its touchpad, and nothing when it
    goes down. Sent on as an OK, a hold that began late in the prompt's first second would reach the page after it, as
    a press the page cannot tell from a new one. While the state has a `prompt`, the input router therefore drops a
    long OK, before and after the second alike; a short OK still answers. The game controller's X, a long OK, does
    nothing on the prompt either.
  - After an answer, keys do nothing until the prompt is gone, for at most a second
    **[owner, 2026-12-12]**: the host closes the prompt as soon as it takes an answer, so
    a prompt still open after a second kept the answer out (an Allow the host found too early, see the prompter). The
    ring then comes back and the keys work again, rather than leave the prompt dead until it times out.
- **Keys:** while a prompt is open it takes every key. An open keyboard stays as it was, behind it, and gets the keys
  back when the prompt closes.
- **Toasts** show at the top of the safe area, in the middle, for 4 s, one at a time (a new one replaces the old):
  "Home Control is paired" and "Pairing failed. Try again from Home Control's Setup." They take no focus and no keys.
- Every text goes in with `textContent`: the name comes from Home Control, which got it from whoever typed it.

## mmc-sim

- **`--pairing tv`** answers prompts on the TV: the hub's prompter is `TVPairingPrompter`, with `--prompt-timeout` as
  its time. It needs `--ui-port`; without it `mmc-sim` refuses to start. `accept`, `decline` and `ignore` are
  unchanged, and `accept` stays the default, so the end-to-end script works as before.
- **`--prompt-arm <seconds>`** is the prompter's arm time (0 to 3600; the prompter's 0.5 by default), for a new prompt
  and for one that shows again after a handoff. The browser tests move the page's clock on faster than `mmc-sim`'s
  runs, so an Allow after the page's faked second can reach `mmc-sim` within its half second: the tests that allow give
  `--prompt-arm 0`, and one gives a minute, to see the page recover from an Allow the host kept out.
- **`--prompt-wake-arm <seconds>`** is the prompter's arm once the screen turned on (0 to 3600; 4.5 by default). The
  test of a prompt that turns the screen on gives 0, for the same reason.
- **Lines:**
  - a page's answer prints `{"event":"promptAnswer","answer":"accept"}`, then the hub's `paired` follows;
  - the hub's new event prints `{"event":"pairingFailed","host":…}`.
- **Toasts:** `mmc-sim` sends them to the pages on `paired` and `pairingFailed`, whatever the pairing mode.

## English and German

All new strings go into `en.js` and `de.js`, with the same keys and placeholders, using "du".

## Tests

- **Swift:**
  - **the prompter:** shown with its id, address, name and time; Allow and Don't allow; an answer to an old id
    ignored; the timeout; a withdrawn prompt returning at once and leaving the state; the rate limit, on a clock the
    test moves; withdrawals: a first one starting no wait, a second within 10 minutes (and one withdrawn before its
    prompt shows) declining the next request without a prompt until 30 s have passed, a third after the wait starting
    it again, a second held open longer than the wait making the address wait 30 s from the withdrawal, not from
    when its prompt showed, one 10 minutes after the last starting none, an Allow forgetting them, another address unaffected, and
    the waits and withdrawals that are over dropped; the arm time: an Allow before it ignored and the prompt still
    open, one at its end taken, Don't allow taken at once, and a later prompt's arm time measured from its own
    `approve`, long after the prompter started and another prompt ended; the arm again (P10): after a handoff and
    after the screen turned on, each for its own time, on the prompter's clock, with the state's `arm` and `armMs`; a
    prompt that opens just after the screen turned on taking the rest of the longer arm, and one after it the usual;
    a re-arm never shortening the arm that runs; the `arm` moving on each re-arm and on no other change of the state,
    and the prompt's time and countdown as they were; no change without an open prompt; a player leaving full screen
    starting the usual arm; the host hearing of each prompt as it opens, in the same step, and of no request declined
    at once;
  - **the router:** a long OK with a prompt open, alone, above the keyboard or with a surface in front, delivered
    nowhere; a short OK and a long MENU still reaching the overlay; with a prompt behind an app handed over to, every
    key but Home delivered nowhere, and Home to the overlay first; the same with a prompt under a player in full
    screen, whose keys reach the player before the prompt opens and the prompt once it is uncovered;
  - **the host:** an Allow before the arm time neither reported nor taken; a prompt that waited behind Steam taking no
    Allow for 0.5 s once the MMC is back, by the platform's word, by Home and by a link from Home Control; a prompt
    that turned the screen on, one that an OK turned the screen on for (the OK reaching no page), one open as the
    display woke by itself, and one open as the screens changed, each taking no Allow for 4.5 s; a prompt under a player
    in full screen taking the player out, reached by no key until it is, then taking no Allow for 0.5 s; one with no
    player in full screen leaving the players and its arm as they were; a new prompt reached by no key but Home from
    the step it opens in, while the power task is busy with a volume key, until the host has looked for a player in
    full screen, a newer one staying so after the host's look for one gone since; a request declined at once within
    its address's wait leaving a player in full screen, and the screen off (P13);
  - **the bridge:** the prompt state and the answer message with their bounds, and the toast message;
  - **the feed:** one-shot messages reach the subscribers and are not kept;
  - **the hub:** `pairingFailed` on a store failure;
  - **`mmc-sim`:** `--pairing tv` and its check; `--prompt-wake-arm` and its bounds; with a real hub and a recorded
    connection, a `hello` without a key prompts on the TV, the page's Allow sends `paired`, and Don't allow sends
    `rejected {declined}`; toasts on the hub's events.
- **Node:** the overlay's prompt model (focus, answer once, countdown text) and string parity; the arm time: OK on
  either button ignored before the second and taken at it, the arrows, Back and Home at once, state pushes every
  500 ms for the same id not starting it again, a new id starting its own, a held OK from within it never answering,
  and an answer the host kept out freeing the keys a second later; a new arm for the same id starting the arm again
  for its `armMs` and keeping the countdown and the focus, a prompt without an arm read as the first, an answer sent
  before a new arm still holding the keys, and a new prompt's first arm as long as its `armMs`, `ARM_MS` only without
  one.
- **Not in the browser:** `mmc-sim` has no player and no screens to change, so the full-screen and screens-change
  cases are tested in Swift only; the Mac app's own part (WebKit's full screen, the screens' notification) is to be
  checked by hand on a Mac.
- **Playwright, WebKit:** a minimal Home Control stand-in in the test tools, a wss client that pins `mmc-sim`'s
  certificate fingerprint as Home Control does, sends `hello` without a key and reads the answers. The specs cover:
  - Allow → `paired` with a 64-hex key (never printed), the toast, then the toast gone after 4 s on the fake clock;
  - Don't allow and Back → `rejected {declined}`, Back within the first second;
  - OK in the first second on either button, and an OK held through it, answering nothing, and the buttons dimmed
    until then; then OK → `paired`;
  - a long OK through `mmc-sim`'s input router after the first second answering nothing; then a short one →
    `paired`;
  - with `--prompt-arm 60`, an Allow `mmc-sim` keeps out → the ring back a second later, and Don't allow still
    declines;
  - with the screen off, a prompt that turns it on → no OK for 5 s, then OK → `paired`;
  - a prompt behind Steam, its first second over → no OK for a second once `handoffEnded` brings the home screen back,
    then OK → `paired` (in the handoff spec);
  - the rate limit → a second request declined with no prompt;
  - a short `--prompt-timeout` → `rejected {timedOut}` and the prompt gone;
  - the client closing → the prompt withdrawn;
  - the prompt above an open keyboard, which keeps its state;
  - German;
  - the layout at 1080p and 2160p;
  - screenshots.

## Out of scope (recap)

First-run setup, a prompt on the home page, other toasts, and any change to protocol v1 or Home Control.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| P1 | The prompt lives in the overlay, above every surface and above the keyboard, and takes every key while open |
| P2 | Focus starts on Allow, so that OK allows, as the pairing help says |
| P3 | Back and Home answer Don't allow |
| P4 | After a declined or timed-out prompt, the same address is declined without a prompt for 30 s; after a withdrawn one too, when the address had another withdrawn within the last 10 minutes **[owner, 2026-12-12]** |
| P5 | Toasts are one-shot messages, not state, so a page loaded later shows none |
| P6 | The hub reports a failed pairing as `pairingFailed`, shown as a toast |
| P7 | `--pairing tv` needs `--ui-port`; `accept` stays the default |
| P8 | A new prompt takes no OK for 1 s on the page and no Allow for 0.5 s on the host; its buttons are dimmed meanwhile, and an answer the host keeps out frees the keys a second later **[owner, 2026-12-12]** |
| P9 | A long press of OK never answers the prompt: the input router drops it while a prompt is open, as Home Control's hold arrives too late to tell when it began **[owner, 2026-12-12]** |
| P10 | A prompt nobody could see arms again when it can be: when a handoff ends, for 1 s on the page and 0.5 s on the host; when the screen turns on, for 5 s and 4.5 s, as the TV lights up some seconds after the display wakes. A prompt that opens within 4.5 s of the screen turning on has the rest of that arm, and a re-arm never shortens one that runs **[designer's call, pending the owner, 2026-12-12]** |
| P11 | A prompt that opens while a surface's player is in full screen, which on macOS covers the overlay, takes the player out of full screen; until it is out, no key but Home reaches the prompt, and then the prompt arms again as after a handoff **[designer's call, pending the owner, 2026-12-12]** |
| P12 | When the Mac's screens change, as when a TV that drops its link while off is turned on with its own remote, an open prompt arms again as when the screen turns on; a TV that keeps its link shows the Mac nothing, and is not covered **[designer's call, pending the owner, 2026-12-12]** |
| P13 | Only a prompt that opens on the TV wakes the screen and takes a player out of full screen: a request declined without one, as during its address's wait, does neither. A new prompt takes no key but Home from the step it opens in until the host has looked for a player in full screen over it **[designer's call, pending the owner, 2026-12-12]** |

## Open questions for the owner

1. **Focus on Allow.** Answered [owner, 2026-12-12]: focus stays on Allow, so that OK allows as the pairing help says,
   and the prompt takes no OK in its first second (P8) and no long OK at all (P9).
2. **The rate limit.** 30 s per address after a decline, a timeout, or a second withdrawal within 10 minutes. A device
   that changes its address is not stopped by it. Longer, or a limit for all addresses together?
3. **The prompt's time.** 60 s by default, with a visible countdown. Is a minute right for finding the remote?
