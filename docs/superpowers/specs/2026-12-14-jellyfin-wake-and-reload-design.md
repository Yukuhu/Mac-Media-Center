# Jellyfin: a screen that is off, and a page that is dead

**Status:** built in pull request 60. CI runs its tests on a Mac; nobody has yet tried it on the Mac under the TV, with a
real screen and a real Jellyfin server. This document says what was built; "As built" lists where that goes beyond the
design. Follows [Jellyfin, part 3](2026-12-10-jellyfin-playback-design.md) and
[power, display and volume](2026-12-09-power-display-volume-design.md), and changes one decision in each. **[owner]**
marks what the owner decided on 2026-12-14; everything marked **[designer's call]** may still be changed.

## Why

Home Control plays to the Mac through the Jellyfin session of the Mac's jellyfin-web. Its launch recipe (its pull
request 295, merged on 2026-12-17 and released in v0.24.0) also opens Jellyfin with `mmc:jellyfin` when it finds no
session, and waits at most 12 s for one. Its design names two states in which a play still fails, both the Mac's to
fix:

1. **The screen is off with Jellyfin in front.** The session is open, so Home Control sends `PlayNow` and nothing
   else. Playback starts behind a dark screen: only a start in a *hidden* Jellyfin turns the screen on (J15).
2. **The Jellyfin page is loaded but dead.** The tile and `mmc:jellyfin` show a page of the same server as it was
   left. A page that never loaded, or whose jellyfin-web lost its session for good, stays that way until the app
   restarts. Home Control's recipe then fails after 12 s, every time.

## What was checked first

**Read in the code:**

- Only the Jellyfin surface tells the host that playback started (`MacApp` gives the playback script to it alone; D18
  keeps scripts out of the other services), and the host ignores every other surface. Only Jellyfin can be started
  from outside the Mac.
- The screen turning off pauses nothing. A film in Jellyfin plays on behind a dark screen. (Not seen on a Mac.)
- The playback script reports every `playing` event of the browser, which a video fires again after each wait for data
  and when the next episode starts by itself. So waking for a start in front, with nothing else changed, could turn a
  TV back on some minutes after someone turned it off.

**Run, with jellyfin-web 12.4 of the test server, signed in as the surface's scripts sign it in, in Chromium:**

- The server stopped for 70 s and started again: no session that Home Control's user can control came back in 90 s.
  The same 20 s after the server was killed and started at once. A fresh load brought the session back in 0.3 s.
- The connection cut with the server still up: jellyfin-web opened a new one at once, and the session stayed.
- jellyfin-web's own `ApiClient.isWebSocketOpen()` answers false on a healthy page. It does not hold the connection in
  12.4, so it cannot be asked.
- The page can ask the server: `GET /Sessions?controllableByUserId=<user>&deviceId=<device>` with the token
  jellyfin-web keeps answered in about 10 ms with the device's one session, and made no second one. This is the
  question Home Control asks. 60 ms after a new load began it listed none, 190 ms after it listed one.

So a restart of the Jellyfin server is the common way to a dead page, more than a failed load at start.

## Approaches

**The screen.**

| | What | Trade-off |
|---|---|---|
| **A** | **The screen turning off pauses what plays in front; a start in Jellyfin then always turns the screen on** | **Nothing plays unseen, resume points stay right, Home Control sees it paused. Holds for every service, and changes W1. Music with the screen off is no longer possible** |
| B | Off stays as it is; every start in Jellyfin turns the screen on | One line. A film left running turns the TV back on at its next wait for data or its next episode |
| C | A start turns the screen on only if Jellyfin was not playing when it went off | A film left running stays dark. More state, and a play from Home Control during such a film stays dark too |

The owner picked A.

**The dead page.**

| | What | Trade-off |
|---|---|---|
| **A** | **When the tile or `mmc:jellyfin` opens Jellyfin, the Mac asks the server, through the page, whether this device has a session. Without one, or with a page that is not on the server, the page is loaded afresh** | **Covers both cases and both ways of opening. One small request per opening. The token stays in the page** |
| B | The surface remembers a load that failed | No request. A server restart stays unfixed |
| C | `mmc:jellyfin` always loads afresh | Simplest. Nothing for the tile; reloads a healthy page during a first sign-in and just after start, and makes "reload" part of what the link means |

The owner picked A.

## The screen

- **Off pauses [owner, W12].** When the screen turns off, the surface in front pauses, as it does when Home leaves it.
  - However it turns off: POWER, the idle time, or the display sleeping for a reason of its own.
  - Home Control hears `power: off` first, as before; then the surface pauses, then the display sleeps.
  - The host does not wait for the page: the display sleeps at once.
  - Home Control and the home screen hear "paused" from the next reading of the surface, as after any pause.
  - Nothing pauses with the home screen in front, or with an app handed over to: the MMC cannot pause Steam.
- **A start in Jellyfin turns the screen on [owner, J19].** Also with Jellyfin in front, where until now nothing
  happened. With the screen on, a start in front changes nothing, as before.
  - It holds for Jellyfin alone, by the playback script's signal (J16): no other surface has one.
  - The screen turns on as for a key: Home Control hears `power: on`, the idle time starts again, and an open pairing
    prompt arms again (W9).
- So with the screen off, Home Control's `PlayNow` and its resume, and Jellyfin's own remote control from a phone,
  show on the TV. Home Control needs no `WAKEUP` for an open session.

## The dead page

- **When [owner, J20].** OK on the Jellyfin tile, and `mmc:jellyfin`. A page that is usable is shown as it was left,
  without a load; one that is not is loaded afresh at the server's start page.
- **Where it is decided [designer's call, J21].** In the host, which both the Mac app and `mmc-sim` run. Where it would
  show the page as it was left (the surface last loaded this server's start page), it first asks its platform whether
  the page is usable. Nothing else changes:
  - another server's page, or none, is loaded as before, without asking;
  - playback that brings Jellyfin to the front never asks: a page that plays is alive;
  - a link on the server from Home Control loads that link, as before.
- **Usable, in this order [designer's call, J22]:**
  1. A page that is loading, or finished loading less than 5 s ago, is usable. Home Control's link can come moments
     after the Mac starts, or again during a sign-in, and jellyfin-web needs a moment to open its session.
  2. A page that is not on the server (a load that failed leaves none) is not usable, signed in or not.
  3. A Mac that is not signed in asks nothing more: the page is usable. Its sign-in card may be up.
  4. Signed in, the Mac asks the server through the page (below). "No session" is not usable. Any other answer is
     usable. A page that gives no answer within 2 s is not usable.
- **The question [designer's call, J23].** A new script, called in the page as the sign-in check is, with the server's
  address and id, the user and the MMC's Jellyfin device. It reads the token jellyfin-web keeps for that server and
  user, and asks `GET <server>/Sessions?controllableByUserId=<user>&deviceId=<device>`, with at most 1.5 s to answer.
  - The server lists a session of this device: **live**.
  - It lists none, or refuses the token (401, 403): **none**.
  - It does not answer, answers anything else (503 while it starts), or the page holds no token: **unknown**, and the
    page is shown as it is. A fresh load would fail too, and the next opening asks again.
- **The token** goes only to the server it belongs to, from the page that holds it: the script asks nothing unless the
  server's address is the page's own origin. It returns one word. The MMC still never sees the token.
- **Seen in the log, and in `mmc-sim`:** the host reports that it loads the page afresh, before it shows it.

**Within Home Control's 12 s.** Home Control sends `mmc:jellyfin` once, again every 2 s only while the Mac does not
report `currentApp = jellyfin`, and once more after its connection to the Mac was lost.

- Every such link asks, also one that finds Jellyfin in front already: the first link may be the only one.
- The question takes about 10 ms on a healthy network, and a fresh load had its session after 0.3 s in Chromium. A
  Mac's WebKit will be slower; how much is for the check by hand.
- The host asks before it shows Jellyfin, so `currentApp = jellyfin` comes that much later than today: at most 2 s,
  when the page gives no answer. A link Home Control sends again meanwhile waits for the same answer (J25), and one
  that comes after it finds the page loading, and changes nothing (J22, step 1).

## mmc-sim

- POWER with a surface in front prints `{"event":"pause","surface":"jellyfin"}` before the display's line. A `surface`
  command that says `playing` while the screen is off prints the line again, for any surface but Jellyfin's.
- `{"command":"surfacePlaying","surface":"jellyfin"}` with Jellyfin in front and the screen off prints
  `{"event":"display","action":"wake"}`.
- `{"command":"jellyfinPage","usable":false}` stands in for a dead page: the next opening prints
  `{"event":"reload","surface":"jellyfin"}` before its `front` line, and the page is usable again. Without the
  command the simulator's page is always usable, so nothing changes for a script that does not send it.

## Tests

- **Swift, on Linux (the host):**
  - the screen turning off pauses the surface in front (POWER, the idle time, the display sleeping by itself), before
    the display sleeps, and nothing with the home screen or a handoff in front;
  - a surface read as playing while the screen is off is paused again, and Jellyfin's is not;
  - a start in Jellyfin in front turns the screen on when it is off, telling Home Control, and changes nothing when it
    is on;
  - the tile and `mmc:jellyfin` show a usable page as it was, and load one that is not afresh, reporting it first;
  - the platform is asked only where the page would be shown as it was, and never for playback coming to the front;
  - while the page is asked: Home, Back, another service, an app handed over to and playback starting keep what they
    brought to the front; keys, links and the pages' messages go on; a second opening waits for the same answer (J25);
  - what comes to the front while something else does, a link, Home or an app handed over to: the window, the keys and
    Home Control agree on the last one asked for, and Home is not dead; nor does Home Control hear of the home page's
    screen behind it (J27);
  - a film that starts in a Jellyfin in front while its page is asked, with the screen on or off, is not paused by the
    answer (J28);
  - the order of J22, as a function of its own: loading, moments ago, not on the server, not signed in, each answer
    of the page, no answer;
  - the whole check as the Mac app runs it, from what the web view says and what the page answers to whether the page is
    usable and what the log says.
- **Node:** the script's three answers; a refused token; a server that is not the page's origin is not asked; nothing
  it returns holds the token.
- **Against the real Jellyfin 12.4, in WebKit and Chromium:** a signed-in page answers live; a page whose connection
  the test holds shut answers none, and after a fresh load live. Stopping the server was run by hand (above), not in
  CI, where the tests share one server.
- **mmc-sim:** the new command, the three lines, and, in the browser tests, a dead page loaded afresh from the tile.
- **macOS (CI):** a surface knows whether it is loading and when it last finished; the window pauses the surface in
  front and no other, and does not pause one that is shown as it is while in front; a page loaded afresh gets a surface
  of its own; the check with a page in a real web view, one that answers and one that does not; a page that a script
  keeps busy counts as not playing, and holds nobody up ([W14](2026-12-09-power-display-volume-design.md)).
- **Not tested anywhere:**
  - the lines of `MacApp` that join these, namely that it hands the check the window's Jellyfin surface, and hands the
    host's `pause` and `reload` on to the window;
  - a page loaded afresh while its player is in full screen, which keeps its web view (J26): the tests have no player,
    and put nothing in full screen (check 9 below);
  - a web content process that is stopped rather than busy, and that it ends once its page is loaded afresh (check 6).

## As built

- **Since the design:** ARD Mediathek and ZDF came in with surfaces of their own. They pause with the screen as every
  service does (W12). Home Control's launch recipe is merged and released.
- **The script follows no redirect**, so that the token goes to the address asked and nowhere else. A server that
  redirects the question counts as `unknown`.
- **What starts by itself while the screen is off pauses too (W12) [designer's call, W13].** A pause stops only what
  plays at that moment. A service may be between two videos then, or still loading one opened by a link, and would play
  on unseen without end. The host therefore has the surface in front pause again whenever a reading, one a second, finds
  it playing with the screen off. Not Jellyfin, whose start turns the screen on (J19).
- **While the page is asked, nothing else waits, and what was asked for last wins [designer's call, J25].** The answer
  takes about 10 ms, 1.5 s when the server does not answer, and 2 s at most. Until then the keys and links of Home
  Control and the messages of the pages go on: another tile, a volume key, the answer to a pairing prompt.
  - Whatever comes to the front meanwhile stays there: another service or an app, by its tile or a link, and the home
    screen, by Home or Back. Jellyfin then does not open.
  - Jellyfin starting to play meanwhile shows that its page is alive: it is not loaded away, whatever it answers.
  - The page is asked once at a time. OK pressed again, or a link after OK, waits for the same answer.
  - The home screen shows nothing of the wait, where the tile used to open at once, and keys go to what is in front
    until Jellyfin is.
- **Another server named while the page is asked:** the host starts over with that one, rather than show or load the
  page it asked about.
- **What is in front changes one at a time, in the order asked for [designer's call, J27].** Links, tiles, Home and
  Back, a start in Jellyfin, and since J25 the page's answer each come in a task of their own. Two changes that
  overlapped could leave one service in the window and the keys going to another, or Home doing nothing, with Home
  Control told of either. A change now waits until the one before it has ended, a hand-over to an app included
  (`FrontChanges`).
  - Nothing slow happens in such a turn: the display wakes, and the page is asked, before it. So nobody notices the
    wait, and a key goes to the home page as soon as Home is pressed, as before.
  - The opening that waits for the page's answer is dropped before a change waits for its turn, and looked at once its
    own has come. So what is asked for after the answer still wins.
  - The home page's word of the screen it shows, home or Settings, takes its turn too. Home Control hears it only while
    neither a surface nor an app handed over to is in front; over an app it was told so before, as if the app had gone.
- **A surface shown as it was left while it is in front stays as it is [designer's call, J28].** The tile's or the
  link's opening may find Jellyfin in front, where a film can have started while the page was asked. The window paused
  whatever was in front before anything came there, so also that film, and nothing started it again. It now pauses, and
  takes out of full screen, only a surface that leaves the front or gets another page (`Front.replaces`). That holds for
  every service.
  - The host still says that the surface comes to the front, and closes the keyboard and ends pointer mode, as for any
    opening ([K4](2026-12-09-typing-into-a-service-design.md)).
- **A page loaded afresh gets a web view of its own [designer's call, J26].** WebKit normally keeps the web content
  process of a web view that stays on the same site. If that process hangs, which is one way for a page to give no
  answer, a new load would wait in it for good, and the page would count as loading, so as usable, at every opening
  after it. The Mac app therefore lets the old surface go before the host shows Jellyfin, and makes a new one with the
  same data: the sign-in stays. A page whose player is in full screen is loaded in the web view it has, which WebKit
  puts back into the window as it leaves full screen.
- **The check is in `MMCHome`** (`JellyfinPageCheck.check`), where Linux tests it: the Mac app only hands over what its
  web view says of the page, and runs the question in it. The wait for the answer is there too: an answer after the 2 s
  is dropped, and the script goes on unheard. A script that throws, or returns anything but a string, counts as an
  answer that is not "no session", so the page is shown as it was.
- **The log** says whether the page is usable without a question, or what it answered, in the app's own words: one of
  the script's three, or that it was none of them, failed or came too late. It never repeats what a page wrote.
- **An update waiting for the screen to turn off** ([updates](2026-12-09-updates-and-signing-design.md), U5) no longer
  waits behind a film left running: the film pauses with the screen, and then nothing plays. The app starts again at
  the home screen, so the film is opened from there.

## Checked by hand on a Mac (needs Home Control's side)

1. A film plays in Jellyfin; POWER turns the screen off and the film pauses; Home Control shows it paused.
2. With the screen off and Jellyfin in front, Home Control plays an episode: the screen turns on and it plays.
3. Restart the Jellyfin server, wait a minute, press OK on the Jellyfin tile: the page loads afresh. Then Home, and the
   tile again: it shows as it was left.
4. With Home Control's launch recipe, after a server restart: OK on a Jellyfin tile plays, and how long it took.
5. Quit Jellyfin's server, start the Mac app, start the server: the tile opens Jellyfin instead of an empty page.
6. With Jellyfin loaded and the home screen in front, stop its web content process (`kill -STOP` on the
   `com.apple.WebKit.WebContent` that belongs to it) and press OK on the Jellyfin tile: within 2 s it loads afresh, and
   works. Then Home, and the tile again: it shows as it was left. The stopped process is gone.
7. OK on Play in Jellyfin, then POWER one second later, before the picture: whether the screen turns on again as the
   film starts, and how long a film takes to start ("Left as it is").
8. A film plays in full screen in Jellyfin, and Home Control's recipe sends `mmc:jellyfin` again: it plays on, in full
   screen (J28).
9. A film in full screen in Jellyfin, paused. Restart the Jellyfin server, wait a minute, and send `mmc:jellyfin` with
   Home Control's launch recipe: the page loads afresh, out of full screen, in the MMC's window, and takes the remote's
   keys (J26).

## Left as it is

- **A dead page is found when Jellyfin is opened, not before.** Nothing loads a hidden dead page again by itself, so
  the first play after a server restart goes through Home Control's recipe and takes some seconds longer. Looking
  after the hidden page by itself would be a later change.
- **A server whose connection jellyfin-web can never open** (a proxy that passes no WebSockets) has no session at any
  time. Its page is loaded afresh at every opening from the tile, at most once in 5 s. Home Control cannot play to
  such a Mac either way.
- **A server that redirects to another address**, such as from `http` to `https`, leaves the page off the address
  Home Control named (J22, step 2). It is then loaded afresh at every opening, at most once in 5 s. The sign-in never
  worked through such an address: Home Control should name the one the server answers at.
- **A page that hangs while it loads** counts as usable for as long as WebKit says that it loads (J22, step 1).
- **A page that hangs in front** stays as it is. Jellyfin's is loaded afresh when it is next opened (J20); another
  service's is not looked at, and stays so until its surface is closed to make room or the app starts again. (Read in
  the code, not seen on a Mac.)
  - It holds up nothing else: the question whether it plays, for now playing, the idle time and an update, is given up
    after 2 s, and the page counts as not playing ([W14](2026-12-09-power-display-volume-design.md)).
  - Two calls into Jellyfin's page have no limit: writing a new sign-in into it, and, once it has loaded, the question
    whether it still holds one. Nothing but that sign-in waits for them. A page that hangs in that very moment keeps its
    web view and its process, also after a fresh load.
- **A start under way as the screen turns off.** A pause stops only what plays. Between OK on Play and the first
  picture, while jellyfin-web asks how to play the film and the server may start to transcode it, and between two
  episodes, nothing plays yet: POWER then finds nothing to pause, and the start that follows turns the screen on again
  (J19). That can be some seconds later. POWER once more turns the screen off and pauses the film.
  - The host cannot tell such a start from Home Control's `PlayNow` in the same seconds. Pausing Jellyfin again, instead
    of turning the screen on, for a start within some seconds after the screen turned off would end this, and would
    lose a play from Home Control that comes as soon. Whether to, and for how long, is the owner's to say.
- **Music with the screen off** ends with W12.
- **Home Control's documents** say that the Mac shows the page as it was and wakes for nothing in front (its launch
  design, facts 3 and 9). They are that repository's to bring up to date.

## Documents that change with it

This document; [power, display and volume](2026-12-09-power-display-volume-design.md) (Off, W1, the new W12, its mmc-sim
and test lists, and W14); [Jellyfin, part 3](2026-12-10-jellyfin-playback-design.md) ("Over Jellyfin itself nothing
changes", J15, the new rows); [Jellyfin, part 1](2026-12-10-jellyfin-design.md) where it says the page opens as it was
left; the design's §9.7 and §12.1 with a line each; [updates](2026-12-09-updates-and-signing-design.md) where it says
when one installs; the README where it describes POWER and the Jellyfin tile; `mmc-sim`'s help; and what CI's Jellyfin
job tests, in [CI and releases](../../dev/ci-and-releases.md).

## Left to the builder

Names; how the host tells the platform to pause; the 5 s, 2 s and 1.5 s; the script's file and its wording of the three
answers; how the tests grow.

## Decisions made here

| # | Decision | Whose |
|---|---|---|
| W12 | The screen turning off pauses the surface in front, however it turns off. Changes W1, which was display sleep alone | owner, 2026-12-14 |
| W13 | A surface in front that starts to play while the screen is off pauses again, Jellyfin's aside | designer's call |
| J19 | A start in Jellyfin turns the screen on with Jellyfin in front too. Changes J15, under which nothing happened over Jellyfin itself | owner, 2026-12-14 |
| J20 | When the tile or `mmc:jellyfin` opens Jellyfin and its page is not usable, the page is loaded afresh; the Mac asks the server, through the page, whether the device has a session | owner, 2026-12-14 |
| J21 | The host decides, where it would show the page as it was left, by asking its platform; nothing else asks | designer's call |
| J22 | Usable: loading or loaded moments ago; else not usable off the server; else usable when not signed in; else by the page's answer, where only "no session" and no answer in time are not usable | designer's call |
| J23 | The question is `/Sessions?controllableByUserId=&deviceId=`, asked by a script in the page with the token jellyfin-web keeps, only of the page's own origin; a server that does not answer leaves the page as it is | designer's call |
| J24 | The host reports a fresh load of a dead page; `mmc-sim` prints it, and has a command that stands in for a dead page | designer's call |
| J25 | While the page is asked nothing else waits; what comes to the front meanwhile stays there, a start in Jellyfin counts as usable, and a second opening waits for the same answer | designer's call |
| J26 | A page loaded afresh gets a web view, and with it a web content process, of its own | designer's call |
| J27 | What is in front changes one at a time, in the order asked for, an app handed over to included | designer's call |
| J28 | A surface in front that is to be shown as it was left stays as it is: it does not pause, nor leave full screen | designer's call |
