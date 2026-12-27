# Content-first home, part 1: Home Control's rows on the TV, and OK plays them

**Status:** built, and merged on 2026-12-10 as pull request 24; this document says what was built. Phase 3
of design §21, after Jellyfin
(Phase 2). Refines design §10 (the home screen), §13 (protocol v1's feed and requests) and §12.2 (OK plays an episode).
Everything marked **[designer's call]** may still be changed.

## Why

The home screen shows the Apps row only. Design §10 puts Home Control's rows above it: Continue watching, Next up, Live
today, and the rest, in the order the household set on the phone, with a hero for the focused tile. OK on a tile
plays it, as Home Control plays anything: Home Control plans it, and either sends Jellyfin's session a `PlayNow`
(which part 3 of Jellyfin brings to the front) or opens a link.

## Settled by the owner

- Phase 3 comes after Jellyfin ("merge and continue" after Jellyfin part 3).
- Layout A (design §10): the hero fills the top half, rows below it, the Apps row last.
- When Home Control is unreachable, only the Apps row stays, with the note (design §10).

## Parts [designer's call]

1. **This part:** the rows and the hero, from Home Control's feed, and OK playing a tile.
2. Previews for the hero's line (`preview`), refreshing Jellyfin's rows on returning home (`refresh`), the long-press
   menu (play from the start), and a warm start from the last feed across restarts.

## The protocol [designer's call on the shapes; design §13 leaves them to the builder]

Two features, used when both `hello.features` and `welcome.features` list them. The MMC's `welcome` then lists
`control.v1`, `jellyfin.v1`, `feed.v1` and `requests.v1`.

| Direction | type | Fields | Feature |
|---|---|---|---|
| HC → MMC | `feed.snapshot` | `version` (integer ≥ 0), `rails` (list of FeedRail) | `feed.v1` |
| HC → MMC | `feed.rail` | `version` (the snapshot's), `rail` (a FeedRail) | `feed.v1` |
| MMC → HC | `play` | `id` (integer), `source`, `item` (a tile's), `from` (`resume` or `start`; part 1 sends `resume`) | `requests.v1` |
| HC → MMC | `playResult` | `id`, `ok`, and when not ok `reasonCode` and `reason` (English); `route` and `service` when known | `requests.v1` |

- **`feed.snapshot`** replaces every row. HC sends one after `welcome`, and whenever it rebuilds them.
- **`feed.rail`** replaces the row with the same `key` in the snapshot of the same `version`. A row the snapshot does
  not have, or another version, is ignored: HC sends a new snapshot instead.
- **FeedRail:** `key` (1–64 characters of `A-Z a-z 0-9 . _ -`), `title` (1–100 characters), `status` (`loading`,
  `ready` or `failed`), `error` (at most 200 characters, with `failed`), `items` (at most 50 FeedTiles).
- **FeedTile:**
  - `source` (1–32 characters of `a-z 0-9 . -`, such as `jellyfin`, `youtube`) and `item` (1–256 characters, opaque):
    what `play` names;
  - `kind` (`movie`, `episode`, `series`, `video`, `live`, `channel`, `app`; anything else reads as `other`);
  - `title` (1–200 characters), `subtitle` (at most 200);
  - `artwork` and `backdrop`: absolute `http` or `https` URLs of at most 2,048 characters, without user info, as
    design §13 says (device-facing, never HC-proxied);
  - `progress` (0 to 1), `startsAt` and `endsAt` (RFC 3339 times);
  - `service` (the service's display name, at most 64 characters);
  - `playableHere` (`yes`, `no` or `maybe`);
  - `hintKey` (optional): `startPage` (OK opens the service's start page, not the item).
- **Limits:** at most 20 rows. A row with a bad `key` or `title` is dropped; a tile without a good `source`, `item` or
  `title` is dropped from its row; an optional field that breaks its rule is left out of its tile, and an unknown or
  missing `playableHere` reads as `maybe`. None of these drops the message. The 1 MiB message limit holds as before.
- **`play`** is sent only for a tile of the current feed, on the welcomed connection, and only if it listed
  `requests.v1`. One `play` waits at a time; the MMC drops another until the first is answered or times out,
  or its connection ends.
- **`playResult.reasonCode`:** `notPlayableHere`, `notFound` (HC no longer has the item), `unreachable` (the service
  or the device's app could not be reached), `failed`. An unknown or missing code reads as `failed`, and the TV then
  shows HC's `reason` after its own words.
- **Answers:** HC answers each `play` once, within 15 s. The MMC gives up after 15 s.

## The MMC [designer's call]

- **The host keeps the feed** while the app runs: the last snapshot and the rows changed since. Unpairing clears it. A
  dropped connection keeps it, for the grace and for a warm start once Home Control is back, until the next snapshot
  (design §10).
- **A Home Control without rows.** Design §19 asks for the Apps row plus "Update Home Control to see your rows" when
  Home Control has the Mac adapter but not `feed.v1`. Home Control before the rows says hello with `control.v1` alone:
  v0.22.0, the first with the Mac adapter, does; v0.23.0 adds `feed.v1` and `requests.v1`. How the host knows (F13)
  [owner, 2026-12-13]:
  - At each welcome the hub notes whether the hello listed `control.v1` but not `feed.v1`. The host reads that for
    the welcome, also when its connection has ended already, and the state tells the page (`homeControlLacksFeed`).
  - It is set before any kept rows show, so no state has rows and the line together.
  - A dropped connection keeps it, as it keeps the rows, so that a restart within the grace changes nothing on the TV.
  - The next welcome reads it again, also when the same Home Control takes over without a drop between.
  - When one without rows is welcomed, the rows shown go: another Home Control's, which it could not play, or the
    kept ones of a warm start. Those kept on disk stay, for a Home Control with rows (F12).
  - Unpairing clears it.
- **The page gets the rows, never a link or a source's id** (decision H4 stands). Each tile reaches the page with:
  - an id made by the host for this feed;
  - its kind, title, subtitle, progress and live times;
  - the service's name;
  - whether it plays here, and its hint;
  - an artwork path on the page's own origin.

  `play` from the page names that id, and the host maps it back to the tile's `source` and `item`.
- **Artwork through the MMC.** The page loads `art/<token>` from its own origin, so its policy stays `img-src 'self'`.
  The host maps each token to a tile's artwork URL in the current feed, fetches it, and serves it:
  - only `image/jpeg`, `image/png`, `image/webp` or `image/gif`, at most 4 MiB, within 10 s;
  - these limits hold while the image downloads, not after: an answer whose head rules it out (not a 200, not one of
    these types, or a `Content-Length` over 4 MiB) is cancelled at its head, and a body that passes 4 MiB is cancelled
    there, so a refused image is never read whole [designer's call, 2026-12-11];
  - at most 6 fetches at a time; the others wait their turn, in the order they were asked for [designer's call,
    2026-12-11];
  - one fetch for a link, however many requests ask for it while it runs. A request that goes away (WebKit stopping it
    on the Mac) gets nothing, and the fetch goes on for the others, and for the cache when there are none; a fetch
    still waiting its turn when nobody waits for it any more is dropped [designer's call,
    2026-12-11];
  - kept in memory, the most recently used: at most 200, and at most 64 MiB together, the least recently used going
    first [designer's call, 2026-12-11];
  - a token the feed does not hold is a 404.

  So a Jellyfin server on plain `http` shows its posters inside a page that cannot load `http` itself: one on the local
  network, by address, `.local` or unqualified name, the only `http` servers App Transport Security lets the Mac reach
  (decision J6 of docs/superpowers/specs/2026-12-10-jellyfin-design.md).
- **OK on a tile:**
  - `playableHere: no`: a toast says "Can't play on this TV" and nothing is sent;
  - otherwise the host sends `play`, and the tile shows a spinner until the answer;
  - `ok`: the spinner goes, except as below. What plays comes to the front by itself, through Jellyfin's session or
    HC's `openLink`;
  - `ok` with the route `jellyfin-session`, from the home screen (F14) [owner, 2026-12-13]:
    - the host waits 15 s more for Jellyfin to start playing, unless it started already, and the spinner stays;
    - the start ends the wait and its spinner, and brings Jellyfin to the front; the answer alone does not (J15 and
      J18 of docs/superpowers/specs/2026-12-10-jellyfin-playback-design.md);
    - a new play, the home screen leaving the front (a surface or a handoff), the connection ending, a Home Control
      taking over and unpairing stop the wait and its spinner; another surface's start does not;
    - no start in time: the spinner goes, and a toast says "Jellyfin didn't start" (design §12.2);
    - so the spinner shows for up to 30 s after OK, 15 s for each wait;
  - not `ok`: a toast with the reason, localised for known codes;
  - no answer in 15 s, or the connection ending or a Home Control taking over before it came: the spinner goes, and a
    toast says "Home Control didn't answer".

## On the TV [designer's call]

- **Rows** sit above the Apps row, in HC's order. There are none before pairing, so the pairing card's row never has
  them below it.
  - A row with tiles shows them, whatever its status, so a row HC reloads keeps its tiles.
  - Without tiles, a `ready` row is not shown, a `loading` row shows its title over three placeholder tiles, and a
    `failed` row shows its title and "Couldn't load this row". Neither takes the focus.
  - The hero keeps its height, and the rows take the rest of the screen. When they do not all fit, the focused row
    slides to the top of theirs, unless everything from an earlier row on fits: the rows always start at a row's top,
    so no row shows cut off under the hero.
- **Tiles** are 16:9, with the artwork, the title below, a progress bar, and a "Live" badge while `startsAt` ≤ now <
  `endsAt` (the page's clock, which redraws at each start and end).
  - The focus ring goes round the picture; the title below grows with it.
  - Until its picture loads, or when there is none, a tile shows a colour of the Apps row's.
  - A tile asks again for a picture that could not be had, as its server may have been starting or a disk spinning up:
    at the first draw 30 s after it failed, then after twice as long each time, up to 10 minutes. A draw comes at every
    key and at every minute. So a server that comes back shows its pictures without a new feed or a restart, and one
    that stays away seldom holds up the pictures of the others.
  - A tile that cannot play here is dimmed under its ring, and its hero line says "Can't play on this TV".
  - While its `play` waits for an answer, a tile shows a spinner, and after an answer through Jellyfin's session
    until Jellyfin starts or its time is up (F14).
- **The hero** shows the focused tile after the focus rests 250 ms (H5):
  - the backdrop, or else the artwork, behind the title, faded into the background as the glow is; one that could not
    be had is asked for again as a tile's picture is;
  - the title, and below it the subtitle;
  - for a tile with progress, "x% watched" after the subtitle ("x % gesehen" in German);
  - a line saying how OK plays it:
    - "Resume in <service>" for a tile with progress;
    - "Play in <service>" otherwise;
    - "Opens the <service> start page" with `startPage`;
    - "Can't play on this TV" for `no`.
- **Focus** follows H6: up and down between rows, left and right within one, each row remembering its tile. When rows
  change, focus stays on the same tile if it is still there, else the same position, as H6 says. Until the first key
  after the page loads, focus follows the start instead, so the rows arriving put it on their first tile (H6 as
  amended on 2026-12-11); after a pairing too, until the next key [owner, 2026-12-12].
- **Unreachable:** after the page's 12 s grace, the rows go, and only the Apps row stays with the note. Within the
  grace, and once Home Control is back until its snapshot, the kept rows show.
- **A Home Control without rows** gets design §19's line. How it shows (F13) [owner, 2026-12-13]:
  - While it is connected, and within the grace after it drops, a quiet line where the rows would be, above the Apps
    row, says "Update Home Control to see your rows here." ("Aktualisiere Home Control, um hier deine Reihen zu
    sehen."). §19's words, with "here" for where the rows would be. It looks like a failed row's note.
  - No rows show with it: those of a Home Control with rows, or kept ones, go when it is welcomed.
  - It is no row: it takes no focus and no key, so focus never moves for it.
  - It does not show while Home Control connects, nor once it is unreachable: the top bar and the note say so then. A
    Home Control that sends rows never shows it, also while its rows load. It goes as soon as one is welcomed, before
    any kept rows show.
- **Toasts**, on the overlay:
  - "Can't play that on this TV" for a tile that cannot play here;
  - "Home Control didn't answer" after 15 s, or as soon as the connection the `play` went out on ends;
  - "Home Control can't play anything right now" when Home Control is not connected or does not take requests;
  - "Jellyfin didn't start" ("Jellyfin hat die Wiedergabe nicht gestartet") when Jellyfin did not start playing in
    time after an `ok` through its session [owner, 2026-12-13];
  - for a failed `play`, the page's words for its code, such as "Home Control doesn't have that anymore"; for
    `failed` with a reason, "Home Control couldn't play that: <reason>".
- **Strings** in English and German.

## mmc-sim

- It lists `feed.v1` and `requests.v1`, keeps the feed, and serves `art/<token>` from its loopback server.
- `play` prints `{"event":"play","source":…,"item":…}`; `playResult` prints `{"event":"playResult","id":…,"ok":…}`
  with the reason code when not ok. Toasts and the spinner show on its pages.
- `--play-timeout <seconds>` (15 unless given) is how long it waits for the answer, and then for
  `{"command":"surfacePlaying","surface":"jellyfin"}`; browser tests shorten it [owner, 2026-12-13].

## Tests

- **Protocol:** fixtures for each message, read and written by the codec; rows and tiles that break a rule are
  dropped, the rest kept; the hub hears the feed and sends `play` only with both features; one `play` at a time.
- **Swift host:**
  - the feed reaches the state with page ids and artwork tokens, no URLs;
  - `feed.rail` replaces one row of the same version, and ignores others;
  - unpair clears it, and a dropped connection keeps it;
  - a hello with `control.v1` alone marks the state as without rows, also when its connection ends before the host
    handles the welcome, kept while away, until a welcome that lists `feed.v1`, with or without a drop between;
    unpairing clears it;
  - no state has rows and that mark together (`HomeControlWithoutRowsTests`): a Home Control without rows that takes
    over, or comes back, drops the rows shown, another one's or kept ones, which then ask nothing; the disk keeps
    them, and kept rows show again for a Home Control with rows only once the mark has gone;
  - OK sends `play` with the tile's source and item, and the answers, failures and the timeout show as they should;
  - a `play` whose connection ends before the answer, by a drop or a takeover, says so at once, and the next OK asks
    the Home Control that is back;
  - after an `ok` through Jellyfin's session (`JellyfinStartWaitTests`, with a stand-in clock and the server named,
    so that a start would come to the front):
    - the spinner stays; no start in time shows "Jellyfin didn't start", the spinner goes, and nothing comes to the
      front;
    - a start in time brings Jellyfin to the front and shows nothing; one before the answer leaves nothing to wait
      for, and the next play waits again;
    - another route or a failure waits for nothing, checked by a bounded wait for no timer;
    - a new play, leaving the home screen, a handoff, the connection ending, a Home Control taking over and unpairing
      stop the wait and its spinner; another surface's start does not; an answer while a surface is in front starts
      none;
    - a timer that fired just as the next play was answered ends no wait but its own;
  - the artwork proxy serves only the feed's images, only images, and only small ones;
  - against a loopback server, the fetcher refuses a body too large by its head at the head, and cuts off one that goes
    on past 4 MiB, counted in the bytes the server got to write; it fetches whole, byte for byte, an image of exactly
    4 MiB that gives no length and comes in many pieces; with a stand-in fetcher, 6 fetches at a time, the waiting
    ones started in the order asked for, one fetch per link that one request going away does not end, and the kept
    images' 64 MiB.
- **Node:** reading rows into the page's model; the hero's lines; the live badge; focus across rows that change.
- **Browser, with mmc-sim and a Home Control stand-in, in WebKit and Chromium:**
  - rows render above the Apps row;
  - focus moves through them, and the hero follows;
  - OK sends `play`, and an answer through a link clears the spinner;
  - a failure shows its toast;
  - an `ok` through Jellyfin's session, under `--play-timeout 2`, with the server named: with no start, the spinner
    stays, then the overlay says "Jellyfin didn't start", the spinner goes, nothing comes to the front, and the focus
    stays; with a start in time, Jellyfin comes to the front and the spinner goes;
  - unplayable tiles say so;
  - artwork loads through the MMC from a local image server;
  - after the grace, unreachable leaves only the Apps row;
  - a Home Control without rows shows the line above the Apps row, which takes no focus, stays within the grace, gives
    way to the unreachable note, and goes once a Home Control with rows takes over; rows of a Home Control with rows
    go when one without takes over;
  - screenshots of the looks.
- **macOS:** the app's scheme handler serves `art/<token>` with the host's artwork, 404 for any other token or a query,
  and answers nothing for a request WebKit stopped.

### As built

- The fixtures are new for `feed.snapshot`, `feed.rail`, `play` and both `playResult`s; `welcome.json` lists the four
  features; `unknown-type.json` is now `x.notYetDefined`, as `feed.snapshot` became a known type. Home Control's
  byte-identical copy of the fixtures needs the same files.
- Node: the page's model reads rows and tiles tolerantly (`model.js`), `feed.js` draws them and words the hero, and
  `prompt.js` words the toasts; their tests are `feed.test.mjs` and `prompt.test.mjs`.
- A Home Control without rows: the hub's `lastWelcomeLacksFeed`, `HomeState.homeControlLacksFeed`, the page's
  `asksForUpdate` (`model.js`) and the line in `render.js`. Tests: `FeedHubTests`, `HomeStateTests`, `HomeHostTests`,
  `HomeControlWithoutRowsTests`, Node `model.test.mjs`, browser `update-note.spec.mjs`, and a layout look and
  screenshot of the line.
- Browser (`feed.spec.mjs`), with a loopback image server that makes its own PNGs (`images.mjs`): rows, focus and the
  hero; artwork through the MMC, a web page refused as artwork, an unknown token, a tile's and the hero's picture that
  failed asked for again; OK, the answer and the spinner; failures and the unplayable tile, with the overlay's toasts;
  a changed row keeping the focus; unreachable after the grace. The layout checks and screenshots cover three looks
  with rows, and now measure only what shows inside the rows' view, and a feed tile's ring round its picture.
- The artwork fetcher is a URLSession delegate, which sees the head before the body and each part of the body as it
  comes; what it keeps stops at 4 MiB. How much more the transport reads before the cut-off lands is not up to the
  fetcher:
  - Apple's URLSession reads in step with its delegate. On a macOS CI runner, 4.1 to 4.4 MiB of an endless 32 MiB body
    were written, the rest past 4 MiB in the kernel's buffers.
  - FoundationNetworking (Linux, so `mmc-sim`) hands the delegate each 16 KiB as an operation on the delegate queue and
    reads on without waiting for it; it never pauses a transfer. A delegate queue made by URLSession runs each of its
    operations on the shared dispatch pool, so while other work fills that pool the delegate falls further behind with
    every MiB: on a Linux CI runner, once 2.1, 3.5, 5.2 and 5.4 MiB behind at its first to fourth MiB. With
    `MMCHomeTests` running beside it on 4 CPUs, 14.8 to 24.4 MiB of the body were written; on a Linux CI runner 4.1 to
    14.5 MiB in 20 runs, and run 49023729079 failed on 8.9 MiB, past the 8 MiB the test allowed. So the fetcher's
    delegate queue runs on a serial dispatch queue that only artwork fetchers use: 4.1 to 4.5 MiB measured the same way
    locally, and 4.1 to 4.4 MiB in 20 runs on a Linux CI runner.
  - The cancel, which reaches the transfer after two turns of a work queue that every session in the process shares,
    let at most 0.3 MiB more through on the Linux CI runner, and the kernel's buffers held at most 0.13 MiB.

  Nothing in FoundationNetworking bounds how far it reads ahead, so the test writes no free-running body: its server
  writes the byte past 4 MiB, then holds the connection, and the fetcher must hang up on that byte. FoundationNetworking
  also holds the 10 s only as the longest wait for more bytes: a server that keeps sending a little keeps its fetch, and
  its turn, as long as it sends. Apple's URLSession documents the 10 s as a limit on the whole fetch.

## Out of scope

- Part 2: `preview` and `refresh`, the long-press menu, a warm start across restarts.
- Home Control's side: the `HomeFeed` and `DevicePlayback` ports, ADR 0010, `ArtworkLinks` (design §14.2–14.4).

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| F1 | Phase 3 comes in two parts; part 1 is the rows, the hero and OK playing |
| F2 | Two features, `feed.v1` and `requests.v1`; `requests.v1` starts with `play` alone |
| F3 | A bad row or tile is dropped, never the message |
| F4 | The page gets host-made tile ids and artwork paths on its own origin, never links or sources' ids |
| F5 | Artwork goes through the MMC, so the page's policy stays `img-src 'self'` and `http` servers on the local network (J6) show their posters; its limits hold while it downloads, 6 fetches at a time, one per link, 64 MiB kept |
| F6 | One `play` at a time, 15 s to answer |
| F7 | The feed is kept in memory across a dropped connection, and cleared by unpairing |
| F13 | A Home Control without `feed.v1` gets design §19's line above the Apps row, read from each welcome: kept through the grace, no focus, and no rows with it |
| F14 | After an `ok` through Jellyfin's session from the home screen, the spinner stays while Jellyfin has 15 s more to start; then "Jellyfin didn't start" |

F8 to F12 are [part 2](2026-12-10-home-feed-part-2-design.md)'s; F13 and F14 came after it.
