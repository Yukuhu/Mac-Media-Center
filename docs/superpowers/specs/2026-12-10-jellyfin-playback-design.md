# Jellyfin, part 3: Home Control plays to the Mac

**Status:** built, and merged on 2026-12-10 as pull request 23; this document says what was built. J19 to J26 came
later: see [a screen that is off, and a page that is dead](2026-12-14-jellyfin-wake-and-reload-design.md). Follows
[part 2](2026-12-10-jellyfin-sign-in-design.md) and design §12.1 ("kept alive") and §12.2. Everything marked
**[designer's call]** may still be changed.

## Why

Home Control plays a Jellyfin episode on a device by sending `PlayNow` to that device's Jellyfin session, through the
Jellyfin server (§12.2, route `jellyfin-session`). For the Mac that session is jellyfin-web's in the Jellyfin surface.
Part 2 signs it in and tells Home Control its device id (`jellyfinClient`). Three things are still missing:

- jellyfin-web's session must accept remote control;
- the session must stay open while Jellyfin is not on the TV, and after a restart;
- when playback starts on a hidden Jellyfin, the TV must show it.

## Settled by the owner

- Part 3 comes next, after the sign-in (answered when part 2 merged).
- Jellyfin is tested against a real server (part 2).

## What was checked against Jellyfin 12.4 first

On the test server of part 2, with a 30-second VP9/Opus clip in a Movies library, jellyfin-web signed in by the
surface's scripts in Chromium and WebKit, and a Home Control stand-in signed in as the same user:

1. **With part 2's sign-in, Home Control cannot play to the Mac.**
   - The device has two sessions: jellyfin-web's ("Jellyfin Web", with its capabilities), and the one the MMC's Quick
     Connect sign-in made ("Mac Media Center").
   - Jellyfin keys a session by client and device id, and jellyfin-web's live connection is counted under the
     token's client. So neither session supports remote or media control.
   - `/Sessions?controllableByUserId=<the user>` lists neither, and `PlayNow` answers 204 and plays nothing.
2. **jellyfin-web signed in through its own form** has one session, and the user can control it.
3. **The MMC's Quick Connect requests made as jellyfin-web's client, "Jellyfin Web"** (same device id) give one
   session, and the user can control it.
   - `PlayNow` with a start position makes jellyfin-web open its player (`#/video`) and direct-play from there.
   - `Pause` pauses it.
   - In WebKit the session is controllable too; the headless WebKit blocks autoplay, which the Mac's surfaces allow
     (`mediaTypesRequiringUserActionForPlayback = []`).
4. jellyfin-web's own requests rename the device to the browser's name ("Safari" on a Mac), whatever name the
   sign-in gave. The device id stays.
5. **Found later, in CI** (2026-12-12), both in Jellyfin's own code:
   - jellyfin-web 12.4 can drop a playback report made while another is on its way: `reportPlaybackProgress` in
     jellyfin-apiclient 1.11.0 overwrites the stored report, which the request on its way no longer reads, and
     deletes it once that request is answered. A `Pause` that lands just after a progress report then never reaches
     the server, which says the clip plays until jellyfin-web's next report, which a paused video may not send. Seen
     twice in 24 CI runs. The MMC's own `nowPlaying` (WebKit's playback state, while Jellyfin is in front) is
     unaffected; Home Control's view of the Jellyfin session comes from the server, as under "Kept alive", and can say
     it plays meanwhile.
   - Once in eight CI jobs, Jellyfin 12.4's server ended itself ("Unhandled Exception", a WebSocketException: the
     remote party closed the WebSocket connection without completing the close handshake, then an
     ObjectDisposedException) as a test closed a page holding jellyfin-web's socket; every later test found no
     server. Most such closes did not crash it, so it looks like a race in the server's socket handling. Whether the
     Mac's own ways of dropping the socket (the app quitting, WebKit's web content ending, the Mac sleeping) can set it
     off is not known.

## One session [designer's call]

- The MMC's Quick Connect requests (Initiate, Connect, AuthenticateWithQuickConnect) identify as jellyfin-web's
  client, `Client="Jellyfin Web"`, with the MMC's device id. The token Jellyfin issues then belongs to jellyfin-web's
  session, the one that receives Home Control's commands.
- This corrects part 2 before any release carried it. A sign-in kept from a build of part 2 still makes two
  sessions; signing out in jellyfin-web and opening Jellyfin again signs in afresh.

## Kept alive [designer's call]

- When the MMC is signed in to the server Home Control named, the Jellyfin surface **loads at start**, hidden, at
  jellyfin-web's start page. After a sign-in it stays loaded too.
- It is **never closed** to make room: the three most recently used other surfaces stay alive as before, and Jellyfin
  besides them.
- While hidden, its web view is **not throttled or suspended** (`WKPreferences.inactiveSchedulingPolicy = .none`), so
  jellyfin-web keeps its connection to the server. Other surfaces keep WebKit's default.
- Leaving Jellyfin pauses its playback, as leaving any surface does, and so does the screen turning off over it (W12
  of [power, display and volume](2026-12-09-power-display-volume-design.md)); jellyfin-web tells the server, and Home
  Control sees it paused.
- A page kept alive can lose its session for good, as when the Jellyfin server restarts. The tile and `mmc:jellyfin`
  then load it afresh (J20).
- Without a server, or before a sign-in, nothing loads at start: Home Control opens Jellyfin with `mmc:jellyfin`
  (part 1), and the sign-in follows (part 2).

## Playback brings Jellyfin to the front [designer's call]

- A script in the Jellyfin surface tells the MMC when a media element in the page starts playing: the `playing` event,
  only when the browser itself fired it (`isTrusted`) and the element plays.
  - The script runs in a content world of its own, with its own message handler, so jellyfin-web's scripts can neither
    call the handler nor change the script.
- When Jellyfin starts playing and is not in front, the MMC brings it to the front, as it was (no new load):
  - from the home screen or another surface, which pauses as always;
  - from an app handed over to, such as Steam, taking the screen back as Home does;
  - waking the display if it sleeps, as a key would.
- Over Jellyfin itself only a screen that is off turns on (J19) [owner, 2026-12-14]; with the screen on, nothing
  changes.
- So Home Control's `PlayNow`, and its "resume" of paused playback, both show on the TV without a key.
- Only the start brings Jellyfin to the front, not Home Control's `playResult` for OK on a tile, even with the route
  `jellyfin-session` (J18) [owner, 2026-12-13, changing design §12.2's accepted step 5]. From the home screen, the MMC
  waits 15 s for the start after that answer, with the tile's spinner, and says "Jellyfin didn't start" if none comes
  (design §12.2, F14 of [the home feed design](2026-12-10-home-feed-design.md)).

## mmc-sim

- With no web view, it prints `{"event":"keepAlive","surface":"jellyfin","server":"http://jf.local:8096"}` where the
  Mac loads the hidden surface (the server without its path).
- `{"command":"surfacePlaying","surface":"jellyfin"}` stands in for jellyfin-web starting playback. If Jellyfin is not
  in front, mmc-sim prints `{"event":"front","surface":"jellyfin"}`, and `{"event":"display","action":"wake"}` first
  if the screen was off. With Jellyfin in front, it prints the display's line alone, and only if the screen was off.
- `{"command":"jellyfinPage","usable":false}` stands in for a page that lost its session: the next opening by the tile
  or `mmc:jellyfin` prints `{"event":"reload","surface":"jellyfin"}` before its `front` line (J24).

## Tests

- **Against a real Jellyfin 12.4 on loopback.** The test server now has a Movies library with one 20-second VP9 and
  Opus clip, which `scripts/ci/jellyfin-test-server.sh` makes with ffmpeg and names in `JELLYFIN_TEST_ITEM`.
  - Browser, in CI's "Jellyfin sign-in" job:
    - in WebKit and Chromium, jellyfin-web signed in by the surface's scripts with the MMC's credentials is **one**
      session, which Home Control's user can control; with part 2's client name, that check fails;
    - in Chromium, with autoplay allowed as the Mac allows it: Home Control's `PlayNow` with a start position plays
      the clip from there; the playback script reports it, and nothing for a made-up event; `Pause` pauses it, sent
      once jellyfin-web has no progress report on its way, so that its pause report is not dropped (item 5);
    - every test leaves its page before it ends, so that jellyfin-web's socket closes with its handshake (item 5;
      no crash in 144 probe runs since); a wait on jellyfin-web's session, its progress reports or the server's play
      state that runs out says what the page and the server told each other, tokens left out, and whether the page
      still holds its sign-in;
    - in WebKit and Chromium, the page signed in drops what its jellyfin-web writes back over the sign-in or removes,
      and stores anything else (J17 of the sign-in design);
    - mmc-sim, signed in, prints the keep-alive, and `surfacePlaying` brings Jellyfin back to the front.
  - Swift, in CI's Linux job: Jellyfin keeps the MMC's device under jellyfin-web's client.
- **Swift, with the stub Jellyfin API:**
  - the sign-in's requests name the client "Jellyfin Web";
  - the host keeps Jellyfin alive at start when signed in to the named server, once, and opening it then resumes it
    while its page is usable; after a sign-in, without loading it again; and not without a sign-in to that server;
  - Jellyfin's playback brings it to the front from the home screen, another surface and a handoff, waking the screen
    first;
  - over Jellyfin itself, a screen that is off turns on and nothing else happens; nothing does for another surface's
    playback;
  - a surface kept alive is never closed, and the three most recently used others stay alive besides it.
- **Node:** the playback script posts for the browser's own `playing` events on playing media only, listens on the
  way down the document, and does nothing without its handler.
- **mmc-sim:** the `surfacePlaying` command, the keep-alive line, and, in the browser tests, playback bringing Jellyfin
  to the front after waking the screen.
- **macOS:**
  - only the Jellyfin surface is unthrottled while hidden;
  - the playback handler is reachable from the script's world, not from the page's, and a made-up event is not
    playback;
  - a surface kept alive waits hidden, is never closed for four others, and comes to the front as it is.

## Checked by hand on a Mac (needs Home Control's side)

1. After the app starts, with the home screen in front, Home Control plays an episode to the Mac: Jellyfin comes to the
   front and plays from Home Control's resume point.
2. The same after the Mac has shown other services for an hour, and while the display sleeps.
3. The same while Steam is handed over: the MMC takes the screen back.
4. Home pauses Jellyfin; Home Control's resume brings it back to the front, playing.
5. With Home Control's launch recipe (see Out of scope), v0.24.1 or later, and a browser tab signed in to Jellyfin as
   Home Control's user open on the Mac: before the first sign-in, OK on a Jellyfin item in Home Control's rows opens
   Jellyfin and plays nothing in the tab, the Quick Connect code shows, Home Control approves it and the item plays,
   or, if that takes longer than 12 s, the TV says Jellyfin was not ready in time and Jellyfin stays open; once it has
   signed in, Home and OK on that item again play it. A play from Home Control's dashboard while the display sleeps and
   Jellyfin has no session wakes the screen first; if it fails, the dashboard says why, and the TV nothing.

## Out of scope

- `play` from the MMC's home screen, and the feed (Phase 3, §12.2).
- Home Control's launch recipe that opens Jellyfin when no session is open (Home Control, §14.5). It was merged there
  on 2026-12-17 as its pull request 295 (its design is `docs/superpowers/specs/2026-12-14-mac-jellyfin-launch-design.md`
  in that repository), released in v0.24.0 the same day, and needs nothing new from the Mac. With no session open,
  Home Control sends `WAKEUP` while the display is off and `mmc:jellyfin`, waits at most 12 s for Jellyfin's session
  (the link starts the sign-in on a Mac that is not signed in), then sends `PlayNow`, all within the `play`'s 15 s;
  if the session does not open in time it answers `failed` with a reason the TV shows. Before the Mac's first sign-in
  Home Control has no session link for it, so in v0.24.0 another Jellyfin client on the Mac signed in as its user (a
  browser tab, Jellyfin Media Player) counted as the Mac's session: the item played there and `mmc:jellyfin` was not
  sent. Home Control's pull request 296, released in v0.24.1 the same day, counts only the session the Mac linked on
  that route, so without a link the Mac has no session and the link goes. Home Control's design left two things to
  the Mac, a loaded page without a session and a display that sleeps while Jellyfin is in front. Both are the Mac's
  now, in [a screen that is off, and a page that is dead](2026-12-14-jellyfin-wake-and-reload-design.md).
- jellyfin-web's device profile through NativeShell, and a native player (§12.3).

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| J13 | The MMC's Quick Connect requests identify as jellyfin-web's client, so that the token makes one, controllable session |
| J14 | Signed in, the Jellyfin surface loads at start and is never closed or throttled |
| J15 | Playback starting in a hidden Jellyfin brings it to the front, from a handoff too, and wakes the display; with Jellyfin in front it wakes the display too (J19) |
| J16 | The playback signal comes from a script in a content world of its own, for trusted `playing` events only |
| J18 | Home Control's `playResult` brings nothing to the front, even through Jellyfin's session: Jellyfin's start does (J15), and the home screen waits for it (F14 of the home feed design) |
| J19 to J26 | The display woken with Jellyfin in front, and a page without a session loaded afresh: in [their own design](2026-12-14-jellyfin-wake-and-reload-design.md) |
