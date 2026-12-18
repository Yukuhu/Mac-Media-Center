# Pointer mode: the remote moves a pointer over a service (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 9. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the input router](2026-12-09-input-router-design.md) and on [the service surfaces](2026-12-09-service-surfaces-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

A service in front gets the remote's arrows, OK and play/pause as keyboard keys. That is enough for a player, but
Prime Video's and DAZN's menus are built for a mouse (T2-F7), and no helper scripts may help yet (D18). §9.4's pointer
mode is the fallback for every service (§11.2, layer 3): the arrows move a pointer the MMC draws over the surface, and
OK clicks there.

## Goals

- A long press of OK, while a service is in front, turns pointer mode on or off.
- In pointer mode:
  - the arrows move a pointer drawn by the overlay, and a held arrow moves it faster;
  - the page sees the mouse move under it, so hover menus open;
  - OK clicks where it is;
  - pushing against an edge of the screen scrolls the page;
  - Back turns pointer mode off;
  - play/pause and the other keys still reach the service as before.
- Home, or another surface coming to the front, turns pointer mode off.
- No OS permission (T2-F18): the mouse events go only to the MMC's own web view, and the system cursor never moves.
- `mmc-sim` does the same, as lines and on the overlay page, so all of it but the web view is tested on Linux.

## Scope

**In:**
- `pointerToggle` in the router's vocabulary (§9.4), and a long press of OK as its key.
- The pointer's position in the home state, sent to the overlay, which draws it.
- In `HomeHost`: the pointer's moves, clicks, scrolls and its end.
- In the Mac app: mouse moves, clicks and scroll-wheel events sent to the surface's web view at the pointer.
- In `mmc-sim`: the same, printed.
- Tests, docs.

**Out:**
- **Pointer mode on the home screen,** which has its own focus engine.
- **A pointer in handoff** (Safari, Steam), which needs the PostEvent permission (T2-F18) and is not planned (§11.4).
- **Dragging and right clicks.**
- **The Mac's own mouse:** it keeps working as a mouse, and the pointer ignores it.

## The key [designer's call]

**A long press of OK** (Home Control's `DPAD_CENTER` with `startLong`) turns pointer mode on or off, while a surface is
in front and the overlay has nothing open. It answers the open question of the router design. On the home screen it
opens the focused tile's menu where the tile has one ([home feed part 2](2026-12-10-home-feed-part-2-design.md), F11);
on the pairing prompt it does nothing ([pairing prompt](2026-12-09-pairing-prompt-design.md)); anywhere else it acts as
one OK.

The Mac's own keyboard now sends Return and keypad Enter as a short press each time, not a held one, so that Return
never toggles pointer mode by accident. Someone at a keyboard has a mouse or a trackpad too. The arrows, Escape and
Home stay held until key-up, as before.

## The pointer

`HomeState.pointer` is the pointer's position, or nil when pointer mode is off. The position is `x` and `y`, each a
share of the screen from 0 to 1, from the top left. It turns on at the middle.

**Moving [designer's call]:**
- one press moves it 2 % of the screen's width, or the same distance up and down on a 16:9 screen;
- a held arrow repeats with the router's own timing (400 ms, then every 120 ms), and each repeat moves 3.5 %, about a
  third of the screen per second;
- the pointer stops at the screen's edges.

**Scrolling [designer's call]:** an arrow that pushes against an edge the pointer is already at scrolls the page that
way, by one step (120 points on the Mac).

**What turns it off:**
- Back, which then does nothing else;
- the long press of OK again;
- Home;
- another surface coming to the front;
- a Home Control link.

### Routing

While a surface is in front and the overlay has nothing open, every command already goes to the surface. `HomeHost`
now sends them on as follows:

| Command | Pointer mode off | Pointer mode on |
|---|---|---|
| ↑ ↓ ← → | the service's keys | move the pointer, or scroll at an edge |
| OK | Return | click at the pointer |
| long press of OK | turns pointer mode on | turns it off |
| Back | the Back rule | turns pointer mode off |
| play/pause, rewind, fast-forward | the service's keys | the service's keys |
| Home | leaves the surface | leaves the surface, and pointer mode |

## Drawing it [designer's call]

The overlay draws the pointer: a ring the size of a large fingertip (2.4rem), white with a dark shadow, so it shows on
any page. It moves with each state message and never takes the mouse itself. The bridge's `state` message gains
`"pointer": {"x": 0.5, "y": 0.5}`, or `null`; the home page ignores it.

## The Mac app

At the pointer, in the web view's own coordinates:
- **move:** a mouse-moved event, so the page's hover menus open;
- **click:** a left mouse-down and mouse-up, sent through the window. The overlay lets the mouse through, so the
  surface gets them as a real click, a user gesture for full screen and sound, unlike a script's `click()` (T2-F18);
- **scroll:** a scroll-wheel event of 120 points.

The system cursor does not move. It stays hidden until the real mouse moves (§9.2).

## mmc-sim

`{"event":"pointer","action":"move","x":0.52,"y":0.5}`, with the action `show`, `move`, `click`, `scroll` (with
`"dx"` and `"dy"`) or `hide`. The overlay page draws the pointer as the Mac app's does.

## Tests

- **Swift, on Linux:**
  - the long press of OK becomes `pointerToggle` only with a surface in front and the overlay closed;
  - the motion: steps, repeats, edges, scrolling;
  - `HomeHost`'s table above, and what turns pointer mode off;
  - the state message's `pointer`;
  - the Mac keyboard's Return as a short press;
  - `mmc-sim`'s lines.
- **Node:** reading `pointer` from the state.
- **Playwright, WebKit:** with a surface in front, the long press shows the pointer in the overlay's middle; an arrow
  moves it; Back hides it.
- **Swift, on CI's macOS job:**
  - the move, click and scroll events are built at the pointer in the surface's window, the scroll turned the right
    way;
  - through the home window, as the app sends them, with a page in the surface in front and the overlay above it:
    the view under the pointer is the surface's, not the overlay's, and the page gets a trusted `mousemove` at the
    pointer's position in CSS pixels; a trusted `mousedown`, `mouseup` and `click` there, with the left button and a
    `detail` of 1; and a trusted `wheel` there that goes down the page (`deltaY` above 0) and scrolls it. The move is
    read before the click and the scroll are sent: after a scroll, WebKit can send the page a mousemove of its own at
    the same point;
  - the click gives the page the user's activation (`navigator.userActivation.isActive` in the click's handler), as
    only a user's click does (T2-F18), where WebKit has `navigator.userActivation`;
  - the pointer is off the page's middle, so that a point read upside down shows.

  **[owner, 2026-12-13]** The move and click checks need a key window: without one, AppKit keeps a window's first click
  from a web view, which does not accept it, and WebKit passes a move only to the page's scroll bars. CI's test process
  has not had a key window in the runs so far. So the test notes whether its window was key as it sent the move, and
  again as it sent the click and the scroll. If it was, the move and click checks are strict. If it was not, a failed
  move or click check is recorded as a known issue: the job stays green, and the log still prints every event the page
  saw, and whether the window was key and the app active, both as the events were sent and as the page was read. A move
  or click that arrives anyway passes. The wheel and the view under the pointer need no key window, and their checks are
  always strict; the wheel has passed in every run so far. Only the home window is used for the page's events. On CI, a
  wheel sent at once after the load to the same page in a surface that was a window's own content view was lost in two
  runs, in a window of 800 by 600 and in one over the whole screen, with the cursor at the screen's top left over
  another window; in a third, that page did not draw twice within 10 s, so no wheel was sent. The home window's page,
  with the cursor in that same place, got its wheel in all three. A failed move, click or wheel check also prints where
  the cursor is, which window is under it, and the page's clock. The app makes its window key when it shows it
  (`HomeWindow.show()`, `NSApp.activate()`), but macOS 14's cooperative activation does not guarantee that (T3-F22). So
  the hand checks below are the evidence for hover and click.

## Checked by hand on a Mac

1. On Prime Video or DAZN, a long press of OK on Home Control shows the pointer; the arrows move it; hover menus open;
   OK clicks.
2. Pushing against the bottom edge scrolls the page; Back hides the pointer.
3. A click on a video's full-screen button works, as a user gesture.

What stays here **[owner, 2026-12-13]**: all three.
- Check 1 is real services' hover menus and clicks, which a test page does not have.
- Check 2 runs the whole chain on a real page, from the remote to the scroll and Back. The macOS job's wheel test, the
  Linux motion tests and Playwright's Back each cover only a part.
- Check 3 is full screen from a click. The macOS job checks that a click is a user gesture only when its window was
  key; when it was not, check 3 is the evidence for that too. The job does not go full screen: WebKit shows full
  screen in a window of its own, with an animation, and on a runner whose test process cannot be the active app that
  would be slow and flaky to check and to leave.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| P1 | A long press of OK toggles pointer mode, only with a surface in front |
| P2 | The Mac keyboard's Return is a short press, so it never toggles pointer mode |
| P3 | Steps of 2 % per press and 3.5 % per repeat; the pointer stops at the edges |
| P4 | Pushing against an edge scrolls the page one step |
| P5 | Back, Home, the long press again or another surface turns pointer mode off |
| P6 | The overlay draws the pointer from the state; the Mac sends mouse events to the surface only |
| P7 | On macOS CI, a missed move or click is a known issue when the window was not key; full screen stays a hand check **[owner, 2026-12-13]** |

## Open questions for the owner

1. **The speed.** 2 % per press and a third of the screen per second while held. Faster, slower, or accelerating the
   longer an arrow is held?
2. **Pointer mode per service.** Should a service remember that it was in pointer mode (DAZN's menus, say), and come
   back in it?
