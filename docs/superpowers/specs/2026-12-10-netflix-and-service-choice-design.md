# Netflix, and the choice of where a service plays

**Status:** built, and merged on 2026-12-10 as pull request 18. Its open question for the owner is settled: the end
gives the answer under "Settled by the owner".
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it): §11.1, §11.3, §11.4, D6,
D18 and D20. Also on [the service surfaces](2026-12-09-service-surfaces-design.md),
[Settings](2026-12-09-settings-and-keyboard-design.md) and [the Steam handoff](2026-12-09-steam-handoff-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Netflix is the next service in §11.1, and the one where "per service" (D6) changes the outcome:
- in the MMC's own web view, Home Control's remote, pointer mode and the on-screen keyboard work, but whether Netflix
  plays there at all, and at what resolution, is Phase 0's question (§6.2);
- in Safari, Netflix plays in 4K, but only a keyboard-class remote reaches it, and browsing needs a mouse (§11.4).

Neither is right for every household, so the owner chooses on the TV (D6, D20). Steam's handoff (PR 15) already does
most of what the Safari side needs.

## Goals

- A Netflix tile on the Apps row.
- In Settings, a choice per service between the MMC and Safari, where a service offers both. Netflix is the first that
  does, and starts on the MMC.
- OK on the tile, or a Netflix link from Home Control, opens Netflix where the choice says. A link to a title opens that
  title.
- §11.3 holds: nothing is injected into Netflix, and its page's title is never read. Home Control hears
  `currentApp = netflix` and the playback state only.
- `/hc` is unchanged: the choice stays on the TV (D20).

## Scope

**In:**
- the Netflix tile;
- the registry's `engines` (`embedded`, `safari`) and `readsTitle`;
- the choice in Settings, kept by the Mac app and by mmc-sim until it exits;
- the Safari handoff, Steam's handoff with Safari named as the app that opens the link.

**Out:**
- **Disney+ and Apple TV+.** Disney+ is a registry entry away, with no choice to make (720p everywhere, §6.1), and
  waits for its terms review (D18). Apple TV+ hands over to the TV app, later (§21).
- **The Chromium helper engine** (D14), which waits for Phase 0.
- **Starting full screen in Safari.** Safari has no full-screen launch (T3-F16), and the MMC cannot send Safari keys
  (§6.3). The setting says so: F on the remote's keyboard makes the player full screen.
- **Choosing the default by Phase 0's results.** Until they exist, Netflix starts on the MMC (below).

## The registry [designer's call]

Two optional fields, for websites only:
- **`engines`:** where the service may play, in the order offered. Values are `embedded` (the MMC's web view) and
  `safari`. The first is the default, and missing means `["embedded"]`. A service with more than one engine gets a
  choice in Settings.
- **`readsTitle`:** whether now playing may read the page's title (default true). Netflix's is false (§11.3): Home
  Control hears its playback state, without a title.

Netflix's entry, after DAZN:

```json
{
  "id": "netflix", "name": "Netflix", "icon": "tv", "link": "https://www.netflix.com/", "hosts": ["netflix.com"],
  "engines": ["embedded", "safari"], "readsTitle": false
}
```

`tv` is a new glyph, a screen on a stand: no brand marks on tiles. Netflix gets no helper scripts, ever (D18). No
service has any yet, and when they come, the registry's terms field keeps Netflix's off.

## The choice in Settings [designer's call]

- A **Services** section lists each service with a choice: "Netflix opens in" with two choices, **Mac Media Center**
  and **Safari (4K)**, the current one marked, and a note:

  > In Safari, Netflix plays in 4K, but Home Control's remote does not reach it. A remote for the Mac does, and
  > browsing needs a mouse. Home brings the home screen back.

- **Fitting it in.** Settings filled the screen at 1080p in the last phase. At TV sizes it becomes two columns: Home
  Control, Language, and Display and power on the left; Services and About on the right, where the fingerprint
  wraps. The focusable rows stay one list: Down from the idle choices goes to the first service's choice.
- OK on a choice sends `{"type":"setEngine","id":"netflix","engine":"safari"}`. The host takes only an engine the
  service offers, puts it in the state, and reports it. The Mac app keeps it in its user defaults as `engine.<id>`, and
  reads back only an engine the registry still offers.
- **The bridge.** The state's `services` lists the services with a choice: id, name, the engines offered, and the
  chosen one. The page draws Services from it, and never gets a link.

## Opening

- **The MMC (`embedded`).** As today: the service's surface, resumed if it is still alive. Native key events, pointer
  mode and the on-screen keyboard, but no scripts.
- **Safari (`safari`).** Steam's handoff, with an app:
  - `Front.handoff` gains `app`, the bundle id that opens the link: `com.apple.Safari` here, nil for Steam, whose
    `steam:` link names its own app;
  - the Mac app opens the link with Safari even when another browser is the default;
  - it watches Safari as it watches Steam: Safari quitting, or the MMC coming to the front, ends the handoff;
  - meanwhile Home Control's keys do nothing but HOME, POWER, WAKEUP and the volume. The remote's Home key and the
    controller's held Home button take the screen back, which hides Safari. Whether macOS lets it come back is Phase 0
    item 4.
- **A link from Home Control** to a host a service claims opens where that service's choice says: a title link opens
  that title, in the surface or in Safari.
- **Home Control** hears `currentApp = netflix` either way. During the handoff it hears no playback state: the MMC
  cannot see into Safari.

## mmc-sim

- The Netflix tile shows, and Settings' choice works until mmc-sim exits.
- OK on the tile with Safari chosen prints `{"event":"front","handoff":"netflix","app":"com.apple.Safari"}`, and
  `handoffEnded` ends it, as for Steam.
- A Netflix link from Home Control prints the same line.
- A choice prints `{"event":"setting","service":"netflix","engine":"safari"}`.

## Tests

- **MMCHomeTests:**
  - the registry's `engines` and `readsTitle`, and their rules (websites only; known engines; no repeats);
  - the state's `services` and the bridge;
  - `setEngine` taken only for an engine offered;
  - opening by the choice, from the tile and from a link;
  - the handoff's `app`;
  - Netflix's title never reaching Home Control or the top bar;
  - the settings read back only an engine the registry offers.
- **MMCSimTests:** the handoff line with its app.
- **Node:** Settings' rows and actions with Services; the strings.
- **Browser (WebKit and Chromium):**
  - the Netflix tile;
  - Services in Settings, in both languages, inside the safe area at 1080p and 2160p;
  - choosing Safari, then OK on the tile handing over;
  - choosing the MMC again opening the surface.
- **MMCMacTests (macOS):** Safari's bundle id resolving to an installed app, and a handoff to an app that is not
  installed ending at once. CI opens no app.

## Checked by hand on a Mac

1. Netflix in the MMC: signs in with the on-screen keyboard; a title plays (Phase 0 item 1); its resolution.
2. Netflix in Safari: OK on the tile opens Safari at Netflix; F makes the player full screen; 4K (Phase 0 item 2).
3. Home from Safari, with Home Control, the remote's Home key and the controller: the home screen comes back (Phase 0
   item 4).
4. A title link from Home Control opens that title, in each engine.
5. Home Control shows `netflix` and play or pause, and never a title.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| N1 | The registry says where a service may play (`engines`); a choice shows in Settings only where there are two |
| N2 | Netflix starts on the MMC, which Home Control's remote reaches; Safari is the 4K choice |
| N3 | Safari is opened by bundle id, whatever the default browser |
| N4 | Netflix's title is never read (`readsTitle: false`); its playback state still is |
| N5 | Settings becomes two columns at TV sizes, with Services and About on the right |
| N6 | The choice is kept per service on the Mac only (D20), and read back only if still offered |
| N7 | A new `tv` glyph for Netflix: no brand marks |

## Settled by the owner

1. Netflix starts in the MMC (N2 stays); Safari stays the 4K choice in Settings.
