# Content-first home, part 2: previews, refresh on return, the tile menu, and a warm start

**Status:** built in the same draft pull request, for the owner to review; this document says what was built. Follows
[part 1](2026-12-10-home-feed-design.md) (Home Control's rows, the hero, OK plays a tile) and design §10, §13 and
§14.3. Everything marked **[designer's call]** may still be changed.

## Why

Part 1 shows Home Control's rows and plays a tile. Design §10 and §14.3 ask for four more things before Phase 3 is
done:

- **Previews.** A Jellyfin tile is "maybe" playable until Home Control has planned it. The hero should say how OK will
  play the focused tile, from a debounced `preview`, not guess.
- **Refresh on return.** Jellyfin's Continue watching and Next up rows refresh every 5 minutes in Home Control. After
  watching, the TV should show where you stopped as soon as you are back home.
- **The tile menu.** A long press of OK opens a small menu: play from the start, and, for a service with a choice of
  engines, open it in the other one (such as Safari for Netflix).
- **A warm start.** After the app starts, the last rows show as soon as Home Control is connected, until its fresh rows
  arrive.

## Settled by the owner

- Phase 3 comes in two parts; this is part 2 ("merge and continue" after part 1).
- When Home Control is unreachable, only the Apps row stays (design §10). Cached rows show only while Home Control is
  connected.

## The protocol [designer's call on the shapes; design §13 names the messages]

All four messages need `requests.v1`, which both sides list already; `feed.v1` gains one optional field. Nothing in
part 1 changes, and a Home Control that never sends these answers is still served as in part 1.

| Direction | type | Fields |
|---|---|---|
| MMC → HC | `preview` | `id` (integer), `source`, `item` (a tile's) |
| HC → MMC | `previewResult` | `id`, `playable` (`yes`, `no` or `maybe`), `route` and `label` when known |
| MMC → HC | `refresh` | `id`, `source`, `rail` (a row's `key`) |
| HC → MMC | `refreshResult` | `id`, `ok`, and when not ok `reasonCode` and `reason` (English) |
| MMC → HC | `play` | as in part 1; `from` is now `start` for "Play from the start" |

- **FeedRail** gains `source` (optional, the same rule as a tile's): the source whose items the row lists, when it
  lists one source's. Only such a row can be refreshed.
- **`preview`** asks how Home Control would play a tile of the current feed on this Mac, without playing it.
  - `playable` replaces the tile's `playableHere` on the TV until the next snapshot.
  - `route` (1–32 characters of `a-z 0-9 . -`) says how: `jellyfin-session` (Jellyfin's session on this Mac),
    `app-link` (a link opened in a service's surface or app) or `start-page` (the service's start page, not the
    item). Others may come.
  - `label` (at most 100 characters) is Home Control's English wording, shown only for a route the TV does not know.
- **`refresh`** asks Home Control to load one row again. It answers `refreshResult`, then sends `feed.rail` if the row
  changed.
- **Limits:** one `preview` and one `refresh` wait at a time, each besides the one `play`. A `preview` gets 5 s, a
  `refresh` 15 s; then the MMC stops waiting, says nothing and sends the next.
- **Reason codes** for `refreshResult`: `notFound` (Home Control no longer has the row), `unreachable` (the source
  could not be reached), `failed`. An unknown or missing one reads as `failed`. The TV shows none: a row that could not
  be loaded again keeps its tiles.

## The MMC [designer's call]

- **Previews.**
  - When the hero has rested on a tile (250 ms, as part 1) whose `playable` is `maybe` and that has not been previewed
    since the last snapshot, the page asks the host to preview it.
  - The host sends one `preview` at a time. A newer ask while one waits replaces any queued one, so the latest focus
    wins and quick scrolling sends at most two.
  - The answer goes into the tile in the state: its `playable`, its `route`, and Home Control's label for an unknown
    route. A new snapshot clears what previews said, so the page asks again about the tile the hero rests on once it
    has rested there; the page's state counts snapshots (the kept rows' included) for this.
  - No answer, or a failure: the tile stays `maybe`, silently; it is not asked again until the next snapshot.
- **Refresh on return.**
  - The home screen comes back from a surface in which something played during that visit.
  - The host then asks Home Control to refresh each row whose `source` is that surface's service id (`jellyfin` for
    the Jellyfin surface), one `refresh` at a time.
  - Not more than once a minute per row.
- **Play from the start.** `play` with `from: start`; everything else as part 1's OK.
- **Open in the other engine.** For a service with a choice of engines (design D20), the app tile's menu opens it once
  in the engine not chosen. Settings' choice stays as it was.
- **Warm start.**
  - The host keeps the last snapshot, with the rows changed since, in a file in its data folder (`feed.json`, readable
    by the owner only), and reads it at start.
  - Once Home Control is connected and speaks `feed.v1`, the kept rows show until its first snapshot of that
    connection.
  - If none comes within 15 s, the kept rows go. Unpairing deletes the file.
  - A Home Control without `feed.v1` welcomed while they show ends them, and they stay kept for one with it (F13 of
    the [home feed design](2026-12-10-home-feed-design.md)) [owner, 2026-12-13].
  - While the kept rows show, nothing is previewed: Home Control's snapshot follows its welcome and clears what an
    answer said. Once that snapshot is taken, the page asks about the hero's tile as for any new snapshot.
  - OK on a kept tile sends `play` as usual; Home Control answers `notFound` if it no longer has the tile.
  - An unreadable or too large file is ignored and replaced.

## On the TV [designer's call]

- **The hero's line** after a preview:
  - `jellyfin-session`: "Resume in Jellyfin" / "Play in Jellyfin" (the tile's service name);
  - `app-link`: as part 1, "Play in <service>" or "Resume in <service>";
  - `start-page`: "Opens the <service> start page";
  - `playable: no`: "Can't play on this TV", and the tile dims;
  - any other route: Home Control's label, else the line as before.
- **The menu.** MENU, or a long press of OK on the home screen, opens it on the focused tile, over the home screen.
  - It opens only where it has something besides OK's own action:
    - a feed tile with progress: "Resume" and "Play from the start";
    - an app tile with a choice of engines: "Open" and "Open in Safari" (or "Open in Mac Media Center" when Safari is
      chosen).
  - Up and down move, OK chooses, Back or Home closes. The focus starts on the first entry.
  - A long press of OK opens the menu only on the home screen, with nothing open above it. In Settings, a panel, the
    dialog and the setup it stays one OK. The input router cannot see the page's layers, so where the home page takes
    the keys it sends a long OK as a key of its own (`Accept`), which the page takes as the menu on a tile that has
    one, and as OK anywhere else. Over a surface it still toggles pointer mode; with the setup, the keyboard or the
    Jellyfin sign-in open it stays OK; on the pairing prompt it does nothing (the
    [pairing prompt](2026-12-09-pairing-prompt-design.md)).
- **Strings** in English and German.

## mmc-sim

- `preview` prints `{"event":"preview","id":…,"source":…,"item":…}`, `previewResult` prints
  `{"event":"previewResult","id":…,"playable":…}`; `refresh` and `refreshResult` likewise.
- `{"command":"surfacePlaying","surface":…}` stands in for playback, as before; returning home after it refreshes.
- `play` prints `"from":"start"` for the menu's entry; the app tile's other engine prints the `front` line for it.
- The warm start keeps `feed.json` in `--data-dir`.

## Tests

- **Protocol:** fixtures for `preview`, `previewResult`, `refresh`, both `refreshResult`s, and a snapshot whose row has a
  `source`; read and written by the codec; a bad `route` or `label` is left out; the hub sends `preview` and `refresh`
  only with `requests.v1`, one of each at a time.
- **Swift host:**
  - a preview reaches the tile in the state, the latest ask wins, a timeout leaves the tile `maybe`, and a snapshot
    clears what previews said;
  - returning home after playback refreshes the surface's rows, once a minute at most, and not after a visit without
    playback;
  - play from the start sends `from: start`; the other engine opens once and leaves Settings' choice;
  - the warm start shows kept rows while connected until the snapshot or 15 s, never while unreachable, and unpairing
    deletes the file; a broken file is ignored; a Home Control without `feed.v1` that takes over ends them, and they
    show again for one with it (`HomeControlWithoutRowsTests`).
- **Router:** a long OK on the home screen is MENU; over a surface it still toggles pointer mode; with the setup or the
  keyboard open it stays OK.
- **Node:** the hero's lines for each route; which tiles have a menu and its entries; the menu's keys.
- **Browser, WebKit and Chromium:** the hero's line after a preview; the menu's play from the start; open in Safari
  from the menu; the refresh after `surfacePlaying` and HOME; kept rows after mmc-sim starts again; screenshots of the
  menu.
- **macOS:** nothing new; the Mac app passes its data folder, as for its pairings.

### As built

- `play`, `preview` and `refresh` share one counter of request ids.
- The warm start's file is written before the page is given the rows, so that rows the page shows are the rows the
  next start shows. A Home Control that does not send `feed.v1` never shows kept rows; they stay kept for one that
  does.
- The fixtures are new for `preview`, `previewResult`, `refresh` and both `refreshResult`s, and `feed-snapshot.json`'s
  Jellyfin row names its `source`. Home Control's byte-identical copy of the fixtures needs the same files.
- Tests: `HomeFeedPart2Tests.swift` (store, previews, refresh, the menu's requests, the warm start and its file),
  `FeedProtocolTests.swift`, the router's and the bridge's tests; Node `feed.test.mjs` and `keys.test.mjs`; browser
  `feed-menu.spec.mjs`, which starts mmc-sim a second time on the same data folder for the warm start, and a layout
  look with the menu open.

## Out of scope

- "More episodes" in the menu (design §10 says it needs data the feed does not carry yet).
- Home Control's side: answering `preview` and `refresh` (design §14.2–14.3).

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| F8 | A `preview` only for a `maybe` tile the focus rests on, once per snapshot; the latest ask wins |
| F9 | Route keys the TV words itself; Home Control's English label only for unknown ones |
| F10 | A row is refreshed only when it names its `source`, after a visit to that service's surface with playback |
| F11 | MENU and a long OK on the home screen open the tile menu; it opens only with a second entry |
| F12 | The warm start keeps the feed on disk, owner-only, shows it only while connected and for at most 15 s |
