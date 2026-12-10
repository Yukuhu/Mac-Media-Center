# Jellyfin, part 3: Home Control plays to the Mac

**Status:** to be built in the next draft pull request, for the owner to review. Follows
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
- Leaving Jellyfin pauses its playback, as leaving any surface does; jellyfin-web tells the server, and Home Control
  sees it paused.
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
- Over Jellyfin itself nothing changes.
- So Home Control's `PlayNow`, and its "resume" of paused playback, both show on the TV without a key.

## mmc-sim

- With no web view, it prints `{"event":"keepAlive","surface":"jellyfin","server":"http://jf.local:8096"}` where the
  Mac loads the hidden surface (the server without its path).
- `{"command":"surfacePlaying","surface":"jellyfin"}` stands in for jellyfin-web starting playback. If Jellyfin is not
  in front, mmc-sim prints `{"event":"front","surface":"jellyfin"}`, and `{"event":"display","action":"wake"}` first
  if the screen was off.

## Tests

- **Against a real Jellyfin 12.4 on loopback** (CI's "Jellyfin sign-in" job), in Chromium, with autoplay allowed as
  the Mac allows it, and in WebKit:
  - jellyfin-web signed in by the surface's scripts with the MMC's credentials is **one** session, which Home
    Control's user can control;
  - in Chromium, Home Control's `PlayNow` with a start position plays the clip from there, and `Pause` pauses it;
  - the playback script reports that playback, once, and reports nothing for a paused clip or a made-up event.
- **Swift, with the stub Jellyfin API:**
  - the sign-in's requests name the client "Jellyfin Web";
  - the host asks to keep Jellyfin alive at start when signed in to the named server, after a sign-in, and not
    otherwise;
  - Jellyfin's playback brings it to the front from the home screen, another surface and a handoff, and wakes the
    screen;
  - nothing happens over Jellyfin, or for another surface's playback.
- **Swift, against the real server:** the MMC's credentials and jellyfin-web make one session.
- **mmc-sim, in the browser tests:** the keep-alive line and the `surfacePlaying` command.
- **macOS:**
  - the Jellyfin surface is not throttled while hidden, and is never closed for others;
  - the playback script, in its own world, reports a page's playing media;
  - other surfaces are unchanged.

## Checked by hand on a Mac (needs Home Control's side)

1. After the app starts, with the home screen in front, Home Control plays an episode to the Mac: Jellyfin comes to the
   front and plays from Home Control's resume point.
2. The same after the Mac has shown other services for an hour, and while the display sleeps.
3. The same while Steam is handed over: the MMC takes the screen back.
4. Home pauses Jellyfin; Home Control's resume brings it back to the front, playing.

## Out of scope

- `play` from the MMC's home screen, and the feed (Phase 3, §12.2).
- Home Control's launch recipe that opens Jellyfin when no session is open (Home Control, §14.5).
- jellyfin-web's device profile through NativeShell, and a native player (§12.3).

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| J13 | The MMC's Quick Connect requests identify as jellyfin-web's client, so that the token makes one, controllable session |
| J14 | Signed in, the Jellyfin surface loads at start and is never closed or throttled |
| J15 | Playback starting in a hidden Jellyfin brings it to the front, from a handoff too, and wakes the display |
| J16 | The playback signal comes from a script in a content world of its own, for trusted `playing` events only |
