# Now playing: what a service plays, for Home Control and the home screen (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 13. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[the service surfaces](2026-12-09-service-surfaces-design.md) and on
[the home screen](2026-12-09-home-screen-design.md), whose top bar already shows what plays.
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

The MMC reports `currentApp` to Home Control, but never `nowPlaying` (§9.5). Home Control's phone sheet treats a change
of `currentApp` or of `nowPlaying.title` within 5 seconds as proof that a link it sent has opened, so `nowPlaying` must
change when another title opens in the same service. The home screen's top bar has a "now playing" line that nothing
fills on a Mac either.

## Goals

- While a service is in front, Home Control is told what it plays: a title, and whether it plays or is paused.
- The title changes when another title opens in the same service.
- Back on the home screen, its top bar shows what was playing, as paused, and Home Control hears the same.
- No script in the service (D18): only what WebKit says about the page.

## Scope

**In:**
- The page's title and WebKit's playback state, read from the surface in front.
- A title cleaned of the service's own name.
- Reporting it on change, to Home Control and to the home screen.
- An `mmc-sim` command that says what the surface in front shows, for browser tests.
- Tests, docs.

**Out:**
- **Position and duration:** they need the page's media element or Media Session, so a script, which waits for the
  terms-of-use review (D18).
- **Netflix's coarse state** (§11.3): Netflix comes in Phase 4.
- **Jellyfin's now playing:** Phase 2.

## What is read [designer's call]

Without a script, WebKit says two things about the page in a surface:

- **Its title** (`WKWebView.title`): on YouTube a video page is titled "Big Buck Bunny - YouTube", on Prime Video
  "Prime Video: The Boys".
- **Its playback state** (`requestMediaPlaybackState`): playing, paused, or no media (WebKit's "none" and
  "suspended").

The Mac app reads both from the surface in front once a second and hands them to the host; the host reports only
changes, so a second's reading costs nothing when nothing changed. A page that hangs does not answer: after 2 s it
counts as having no media ([W14](2026-12-09-power-display-volume-design.md)).

## The title [designer's call]

The page's title, with the service's own name taken off, as the registry names the service:

| Page title | Title |
|---|---|
| `Big Buck Bunny - YouTube` | `Big Buck Bunny` |
| `(3) Big Buck Bunny - YouTube` | `Big Buck Bunny` (YouTube's count of notifications goes too) |
| `Prime Video: The Boys` | `The Boys` |
| `Bundesliga \| DAZN` | `Bundesliga` |
| `YouTube` | none |
| `Some page` in the `web` surface | `Some page` |

- The name goes from the end after ` - `, ` – `, ` — ` or ` | `, and from the start before `: `, ` - `, ` – `, ` — ` or
  ` | `. Upper and lower case do not matter.
- A title that is empty once trimmed, or is only the service's name, is no title.
- Titles are cut at 300 characters, as the home screen's are.

## What is reported [designer's call]

| The surface in front | `nowPlaying` |
|---|---|
| plays media | `{"title": …, "state": "playing"}` |
| has paused media | `{"title": …, "state": "paused"}` |
| has no media, but a title | `{"title": …, "state": "idle"}`: the title is what Home Control's sheet waits for |
| has neither | none |

- **Back on the home screen:** the Mac app pauses the surface it leaves, so what was playing or paused is reported as
  `paused`, with its title; an `idle` one is no longer reported. The home screen's top bar shows the same.
- **Another service** coming to the front clears it until that service's page is read. The same service again keeps
  it, and a new page there changes the title once the page is read.
- A reading for a surface that is no longer in front is ignored.
- `position` and `duration` are never sent (Out, above).
- The title is never logged: logs say only that what plays changed.

## mmc-sim

`{"command":"surface","title":"Big Buck Bunny - YouTube","playback":"playing"}` says what the surface in front shows,
as the Mac app's reading would: `playback` is `playing`, `paused` or `none`, and `title` may be left out. Without a
surface in front it prints an error line. What Home Control and the home page are told follows as in the Mac app.

## Tests

- **Swift, on Linux:**
  - the title: each row of the table above, the separators, case, the notification count, empty and name-only titles,
    the 300-character cut, and the `web` surface;
  - what is reported for each playback state, only on change, at home as paused, cleared for another service, kept for
    the same one, and a stale reading ignored;
  - `mmc-sim`'s `surface` command, read strictly.
- **Playwright, WebKit:** Home Control opens a YouTube link, the surface plays, and Home Control gets `nowPlaying` with
  the clean title; Home brings the home screen back, its top bar shows the title as paused, and Home Control hears
  `paused`.
- **Swift, on CI's macOS job:** a surface with a titled page reads its title, and no media, also while the page hangs.

## Checked by hand on a Mac

1. Opening a YouTube video from Home Control: Home Control's sheet shows it as opened, with the video's title, and
   playing.
2. Pausing it with the remote: Home Control shows it paused within a second or two.
3. Another video from Home Control in the same surface: the title changes.
4. Home: the home screen's top bar shows the title, paused.
5. Prime Video and DAZN: the titles read well, without the service's name.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| N1 | The page's title and WebKit's playback state, read once a second from the surface in front; no script |
| N2 | The title loses the service's name, at either end, and YouTube's notification count |
| N3 | A page with a title but no media is reported as `idle`, so Home Control sees the title change |
| N4 | At home, what was playing or paused is reported as `paused`; `idle` is dropped |
| N5 | Another service clears it until its page is read; stale readings are ignored |
| N6 | No position or duration until helper scripts are allowed |

## Open questions for the owner

1. **Titles from pages.** Page titles are what a service chooses to show, and sometimes say more than the title of the
   video (a channel, an episode number). Good enough until helper scripts can read the player, or should the MMC report
   only the service and the state?
2. **At home.** Should the home screen keep showing what was paused when leaving a service, or show nothing once the
   service is not in front?
