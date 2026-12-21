# Service surfaces: OK on a tile opens the service on the TV (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 8. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the home screen](2026-12-09-home-screen-design.md) (its registry and Apps row), on
[the input router](2026-12-09-input-router-design.md) and on [the Mac app shell](2026-12-09-mac-app-shell-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

The Mac app shows the home screen and pairs with Home Control, but OK on YouTube, Prime Video or DAZN only writes a
line to the log, and a link Home Control sends goes nowhere. §9.2's service surfaces are the next step on Phase 1's
path: each service in its own web view on the TV, its sign-in kept, driven by the same remote.

## Goals

- OK on a website tile opens that service full screen in its own web view, its sign-in kept across restarts.
- A link from Home Control (`openLink`) opens in the service that claims its host, or in a plain web surface.
- While a service is in front, the remote's keys reach it as the keys of a keyboard would.
- Back goes back inside the service, and leaves it only at its first page. Home returns to the home screen and keeps
  the service, so OK on its tile resumes it.
- Home Control sees which service is in front (`currentApp`, §9.5).
- `mmc-sim` does the same, as lines, so all of it but the web views is tested on Linux.

## Scope

**In:**
- In the registry: the hosts each website service claims, and a link's service.
- In `HomeState`: the service in front.
- In the input router: a service in front gets the page commands; Home leaves it.
- In `HomeHost`:
  - opening a tile's service, and a Home Control link;
  - Back and Home;
  - `currentApp`.
- Portable helpers, tested on Linux:
  - the native key for each command;
  - the Back rule;
  - the Safari-style user agent;
  - which surfaces stay alive;
  - each service's data store.
- In the Mac app:
  - the service surfaces between the home page and the overlay;
  - their data stores and user agent;
  - the keys sent to them;
  - Back, Home and resuming.
- In `mmc-sim`: the same behaviour, printed.
- Tests, docs.

**Out:**
- **Helper scripts** (§11.2): the terms-of-use review of D18 has not been done, so no script is injected into a
  catalogue website's surface. Such a surface gets native key events only, as §11.2 prescribes where scripts are not
  allowed. Pointer mode comes later.
  - Since [generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md) (owner, 2026-12-13), the `web`
    surface runs §11.2's generic layer for websites outside the catalogue: the remote's arrows move a focus ring
    between a page's clickable things, and OK clicks the focused one.
  - **[owner, 2026-12-13]** Nothing is injected into Netflix's pages, as the README promises. The `web` surface
    keeps the script out of every page on a host a catalogue website claims, and on a fixed list, Netflix's
    included, even where a website's link leads: it decides as the main frame's navigations are allowed and made
    ([generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md), G21).
  - In a few cases, keeping it out rests on WebKit behaviour that Apple does not document. They are listed in that
    design's [limits](2026-12-13-generic-spatial-navigation-design.md#limits-for-the-owner-to-look-at). Where it
    fails, the script is loaded into the page, reads the host and stops at once, before it listens to a key or
    changes the page (G13). The promise is then broken, with the harm kept to that. **[owner, 2026-12-14]** The
    owner accepts that risk.
  - **[owner, 2026-12-21]** ARD's and ZDF's terms were read and allow the generic layer, so their own surfaces
    run it too ([ARD and ZDF](2026-12-21-ard-zdf-and-regions-design.md)).
- **Typing into a service with the on-screen keyboard.** A keyboard attached to the Mac types into the service, which
  is enough to sign in during setup (§17).
- **Netflix, Disney+, Jellyfin, the Chromium helper and handoff** (Steam, §11.4): their tiles still only log.
- **What plays:** now-playing from a service and media keys.
- **Any change to protocol v1 or to Home Control.**

Phase 0 decides whether each service plays in WKWebView (§21); a service that does not moves to the Chromium helper
later. Nothing here assumes the answer.

## The registry [designer's call]

A website entry names the hosts it claims:

```json
{ "id": "youtube", "name": "YouTube", "icon": "play", "link": "https://www.youtube.com/",
  "hosts": ["youtube.com", "youtu.be"] }
```

- **Rules:**
  - only website entries have `hosts`, and each has at least one;
  - a host is a lowercase DNS name;
  - the entry's own link must be claimed by its hosts.
- **Matching:** a link's host matches a host that is the same or a parent domain, so `www.youtube.com` and
  `m.youtube.com` are YouTube. No two entries may claim the same host.
- `ServiceRegistry.service(for: link)` gives the entry that claims an `https` link, or nil.
- **First hosts:**
  - YouTube: `youtube.com`, `youtu.be`;
  - Prime Video: `primevideo.com`;
  - DAZN: `dazn.com`.

## Which surface is in front

`HomeState.service` holds the surface in front: a service's id, `web` for a link no service claims, or nil for the home
screen. It is not part of the bridge's `state` message: the pages do not need it.

### The router [designer's call]

While a service is in front:
- **The overlay first:** when it shows a prompt or the keyboard, keys go to it as before, and Home goes to it first.
- **Home** leaves the service (the home screen comes to the front, the service stays alive), then goes to the home
  page, which returns to its start.
- **Every other page command goes to the service,** and a held arrow repeats as before (router design R5). Volume and
  power stay native.

### The keys a service gets [designer's call]

Native key events, as a keyboard attached to the Mac would send them (§9.4, §11.3):

| Command | Key the service gets |
|---|---|
| `up`, `down`, `left`, `right` | ↑ ↓ ← → |
| `ok` | Return |
| `playPause` | Space, which YouTube, Prime Video and DAZN's players take as play/pause |
| `rewind`, `fastForward` | ← and →, which their players take as seeking back and forward |
| `back` | none: the Back rule below |
| `menu`, `info`, `next`, `previous`, `stop` | none: ignored until helper scripts (§11.2) map them per service |

The `web` surface gets the same keys. On a website outside the catalogue, the generic layer hears ↑ ↓ ← → and Return
first; a key it used, to move its focus or to click, goes no further. So there, rewind and fast-forward move the focus
as ← and → do, unless the page is in full screen
([generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md)).

### Back [designer's call]

Back in a service is decided where the web view is (§9.4: "back goes back inside the service and only leaves it at
its top level"):
1. A video or page in full screen leaves full screen.
2. Else, if the surface has a page to go back to, it goes back.
3. Else the service is left, as Home would.

Per-service rules (§11.2) can refine this once helper scripts are allowed.

### Full screen and the overlay [owner, 2026-12-12]

On macOS WebKit shows a player in full screen in a window of its own, above the MMC's window, the overlay included. A
pairing prompt that opens then takes the player out of full screen, as Back would, so that it can be seen; until the
player is out, no key but Home reaches the prompt, and then the prompt arms again
([pairing prompt](2026-12-09-pairing-prompt-design.md), P11). A request declined without a prompt, as during its
address's wait, leaves the player in full screen (P13). The on-screen keyboard and the volume indicator are not
handled this way: over a player in full screen they stay behind it.

### Opening

- **A tile:**
  - **a website tile** brings its service to the front;
  - **a service already alive is resumed** as it was left, not reloaded;
  - **the other tiles** (Jellyfin, Steam) still only log, until their phases.
- **A Home Control link (`openLink`):**
  - **an `https` link** opens in the service that claims its host, else in the `web` surface;
  - **an alive surface** loads the link;
  - **any other scheme** is ignored and logged.
- **`currentApp`:** while a surface is in front, the state reported to Home Control (§9.5) names it; back on the home
  screen, it is again the home page's screen.

## The Mac app

- **The stack.** The home page is at the bottom and the overlay on top. The surfaces sit between them, one web view
  each, and only the one in front is shown. Showing a surface makes it the window's first responder, so a keyboard on
  the Mac types into it.
- **Alive surfaces [designer's call].** At most 3 surfaces stay alive. Opening a fourth closes the one used least
  recently (§9.2 leaves the number to the builder: a web view that plays video can take several hundred MB). A
  surface's web content process that ends reloads that surface's page.
- **Leaving a surface pauses its media**, so nothing plays behind the home screen. Coming back does not restart it.
- **Leaving a surface takes its player out of full screen first [owner, 2026-12-12]**,
  as Back does: on macOS WebKit shows a player in full screen in a window of its own, which would otherwise stay above
  the MMC's window, holding the hidden page, and show a black or frozen picture over the home screen while the keys go
  to a page nobody sees. WebKit puts the page back a moment later, and the surface counts as in full screen until it
  has: a pairing prompt that opens meanwhile still takes it out, and waits for it
  ([pairing prompt](2026-12-09-pairing-prompt-design.md), P11). This needs WebKit's real full screen, so it is checked
  by hand on a Mac, below.
- **Data [designer's call]:**
  - each service keeps its own persistent website data store, so sign-ins survive restarts and services share no
    cookies;
  - the store's identifier is a random UUID made the first time and kept in the user defaults;
  - the `web` surface's store is not persistent (§9.2).
- **User agent:** a Safari-style one (§9.8, T1-F21). WebKit's own string, followed by `Version/<Safari's version>
  Safari/605.1.15`, which is what Safari sends. Safari's version is read from the installed Safari; without it, WebKit's
  string stays as it is.
- **Navigation:**
  - inside a surface, `https` navigations and `about:blank` are allowed, wherever they lead (sign-in pages are often on
    other hosts);
  - anything else is cancelled and logged without its query;
  - a link that asks for a new window opens in the same surface;
  - a surface never gets a bridge handler (§15).
- **Keys:** each key is a key-down and a key-up sent to the surface's web view, through the window, so the app's own
  key monitor does not see it again.

## mmc-sim

`mmc-sim` keeps the surface in front as the Mac app does. It has no web views, so it prints:
- `{"event":"front","surface":"youtube"}` when a surface comes to the front, and `"surface":"home"` when the home screen
  does;
- `{"event":"serviceKey","command":"down","repeat":false}` for each key sent to the surface;
- Back in a surface always leaves it, as a surface with no page to go back to would.

A website tile's `open` line and the hub's `openLink` line print as before.

## Tests

- **Swift, on Linux:**
  - the registry's hosts, their rules and a link's service;
  - routing with a surface in front: the overlay first, Home, repeats, native commands;
  - `HomeHost`: opening a tile, resuming, a Home Control link (claimed, unclaimed, not `https`), Back (inside and
    leaving), Home, `currentApp`;
  - the native keys;
  - the Back rule;
  - the user agent;
  - the alive-surface list;
  - the data stores' identifiers;
  - `mmc-sim`'s lines.
- **Swift, on CI's macOS job:**
  - a surface's web view gets the arrow, Return and Space keys as key events in its page (a local test page);
  - each service gets its own persistent store, and the `web` surface a non-persistent one;
  - the user agent ends with Safari's token;
  - opening, Home and the alive-surface limit change which web view is shown.
- **Playwright:** the remote tests that open a tile now see the keys go to the service, and Home bring back the home
  page.

## Checked by hand on a Mac

1. OK on YouTube opens it full screen; the arrows, Return and Space reach it; Back goes back, then leaves.
2. Home returns to the home screen; OK on YouTube again resumes where it was.
3. Signing in with a keyboard attached survives a restart.
4. A link sent from Home Control opens in the right service.
5. Whether Prime Video and DAZN play at all in WKWebView is Phase 0's question (§21); note what happens.
6. A YouTube video in full screen, then Home: the home screen shows at once, not a black or frozen picture, and the
   remote moves its focus; OK on YouTube again shows the video paused, out of full screen. The same with a link from
   Home Control that opens another service, and with Steam handed over to and quit.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| V1 | A website entry names the hosts it claims; a link's host matches a host or a subdomain of it |
| V2 | `HomeState.service` holds the surface in front; it is not sent to the pages |
| V3 | With a surface in front, page commands go to it as native keys; Home leaves it; the overlay still comes first |
| V4 | Space is play/pause, ← and → seek; menu, info, next, previous and stop do nothing until helper scripts |
| V5 | Back leaves full screen, else goes back, else leaves the service |
| V6 | At most 3 surfaces stay alive, least recently used closed first; leaving one pauses its media |
| V7 | Each service has its own persistent data store, by a UUID kept in the user defaults; `web`'s is not persistent |
| V8 | A Safari-style user agent from the installed Safari's version |
| V9 | No helper scripts on a catalogue website until the terms-of-use review (D18). Websites outside the catalogue get the generic layer in the `web` surface, which loads it into no catalogue host's page ([generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md); this second half **[owner, 2026-12-13]**). ARD and ZDF are reviewed, and get the generic layer ([ARD and ZDF](2026-12-21-ard-zdf-and-regions-design.md)) **[owner, 2026-12-21]** |
| V10 | A pairing prompt takes a player out of full screen, which on macOS covers the overlay **[owner, 2026-12-12]** |
| V11 | Leaving a surface takes its player out of full screen first, so that WebKit's window does not stay over the home screen **[owner, 2026-12-12]** |

## Open questions for the owner

1. **The terms-of-use review (D18).** Helper scripts for YouTube, Prime Video and DAZN wait for it. Should the builder
   do the review now, and record the outcome in the registry?
2. **Three surfaces alive.** Enough, or should only the last service stay alive to save memory?
3. **Full screen.** §11.1 plans YouTube's watch page full screen. Without a helper script, a video goes full screen
   only by the player's F key, which the remote does not send. Should a command map to F (MENU, say), or does full
   screen wait for helpers?
