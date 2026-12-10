# Content-first home, part 1: Home Control's rows on the TV, and OK plays them

**Status:** to be built in the next draft pull request, for the owner to review. Phase 3 of design §21, after Jellyfin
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
- **Limits:** at most 20 rows. A row with a bad `key` or `title` is dropped; a tile that breaks a rule is dropped from
  its row; neither drops the message. The 1 MiB message limit holds as before.
- **`play`** is sent only for a tile of the current feed, on the welcomed connection, and only if it listed
  `requests.v1`. One `play` waits at a time; the MMC drops another until the first is answered or times out.
- **`playResult.reasonCode`:** `notPlayableHere`, `notFound` (HC no longer has the item), `unreachable` (the service
  or the device's app could not be reached), `failed`. An unknown code shows HC's `reason`.
- **Answers:** HC answers each `play` once, within 15 s. The MMC gives up after 15 s.

## The MMC [designer's call]

- **The host keeps the feed** while the app runs: the last snapshot and the rows changed since. Unpairing clears it. A
  dropped connection keeps it, for the grace and for a warm start once Home Control is back, until the next snapshot
  (design §10).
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
  - kept in memory, the 200 most recently used;
  - a token the feed does not hold is a 404.

  So a Jellyfin server on plain `http` shows its posters inside a page that cannot load `http` itself.
- **OK on a tile:**
  - `playableHere: no`: a toast says "Can't play on this TV" and nothing is sent;
  - otherwise the host sends `play`, and the tile shows a spinner until the answer;
  - `ok`: the spinner goes. What plays comes to the front by itself, through Jellyfin's session or HC's `openLink`;
  - not `ok`: a toast with the reason, localised for known codes;
  - no answer in 15 s: a toast "Home Control didn't answer".

## On the TV [designer's call]

- **Rows** sit between the pairing card's row and the Apps row, in HC's order:
  - a `ready` row with no tiles is not shown;
  - a `loading` row shows its title over three placeholder tiles;
  - a `failed` row shows its title and "Couldn't load this row".
- **Tiles** are 16:9, with the artwork, the title below, a progress bar, and a "Live" badge while `startsAt` ≤ now <
  `endsAt` (the page's clock).
  - A tile that cannot play here is dimmed, and its hero line says "Can't play on this TV".
- **The hero** shows the focused tile after the focus rests 250 ms (H5):
  - the backdrop, or else the artwork, behind the title;
  - the title, and the subtitle;
  - for a tile with progress, "x % watched";
  - a line saying how OK plays it:
    - "Resume in <service>" for a tile with progress;
    - "Play in <service>" otherwise;
    - "Opens the <service> start page" with `startPage`;
    - "Can't play on this TV" for `no`.
- **Focus** follows H6: up and down between rows, left and right within one, each row remembering its tile. When rows
  change, focus stays on the same tile if it is still there, else the same position, as H6 says.
- **Unreachable:** after the page's 12 s grace, the rows go, and only the Apps row stays with the note. Within the
  grace, and once Home Control is back until its snapshot, the kept rows show.
- **Strings** in English and German.

## mmc-sim

- It lists `feed.v1` and `requests.v1`, keeps the feed, and serves `art/<token>` from its loopback server.
- `play` prints `{"event":"play","source":…,"item":…}`; `playResult` prints `{"event":"playResult","id":…,"ok":…}`
  with the reason code when not ok. Toasts and the spinner show on its pages.

## Tests

- **Protocol:** fixtures for each message, read and written by the codec; rows and tiles that break a rule are
  dropped, the rest kept; the hub hears the feed and sends `play` only with both features; one `play` at a time.
- **Swift host:**
  - the feed reaches the state with page ids and artwork tokens, no URLs;
  - `feed.rail` replaces one row of the same version, and ignores others;
  - unpair clears it, and a dropped connection keeps it;
  - OK sends `play` with the tile's source and item, and the answers, failures and the timeout show as they should;
  - the artwork proxy serves only the feed's images, only images, and only small ones.
- **Node:** reading rows into the page's model; the hero's lines; the live badge; focus across rows that change.
- **Browser, with mmc-sim and a Home Control stand-in, in WebKit and Chromium:**
  - rows render above the Apps row;
  - focus moves through them, and the hero follows;
  - OK sends `play`, and the answer clears the spinner;
  - a failure shows its toast;
  - unplayable tiles say so;
  - artwork loads through the MMC from a local image server;
  - after the grace, unreachable leaves only the Apps row;
  - screenshots of the looks.
- **macOS:** the app's scheme handler serves `art/<token>`, and nothing else new.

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
| F5 | Artwork goes through the MMC, so the page's policy stays `img-src 'self'` and `http` servers show their posters |
| F6 | One `play` at a time, 15 s to answer |
| F7 | The feed is kept in memory across a dropped connection, and cleared by unpairing |
