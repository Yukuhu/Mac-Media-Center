# Jellyfin: a screen that is off, and a page that is dead — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or
> superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The screen turning off pauses the surface in front and a start in Jellyfin always turns it on; the Jellyfin
tile and `mmc:jellyfin` load a page afresh when it has no session, and show a usable one as it was.

**Architecture:** Both rules are decided in `HomeHost` (`Sources/MMCHome`, built and tested on Linux), which the Mac
app and `mmc-sim` share. The host tells its platform to pause through a new event, and asks it whether the Jellyfin
page is usable through a new `Platform` closure. The order of that check (J22) is a pure function in `MMCHome`; the
Mac app only reads its web view and runs one new script in the page.

**Tech stack:** Swift 6 (swift-testing), WKWebView on macOS 15, the page scripts in `Sources/MMCHome/Resources/jellyfin`
(plain JavaScript, tested with `node --test` and Playwright).

**Spec:** [the design](../specs/2026-12-14-jellyfin-wake-and-reload-design.md). Decision numbers (W12, J19 to J24) are
its.

## Global constraints

- Work test-first: each test is seen to fail before the code that passes it is written.
- `Sources/MMCMac` and `Tests/MMCMacTests` do not build on Linux. Check them with a type-check stand-in and careful
  reading; macOS CI on the draft pull request confirms.
- Swift: `. ~/.local/share/swiftly/env.sh`, `TMPDIR` under `~/.cache`, every build and test under
  `taskset -c 8-15,24-31`.
- Browser tests run here with `HOME_UI_BROWSERS=chromium`; CI runs WebKit.
- Commits follow Conventional Commits and use the identity in the repository's git config. Nothing is merged.
- The values the design fixes: 5 s after a load finished, 2 s for the page's answer, 1.5 s for the server's; the
  script's words `live`, `none`, `unknown`; the lines `{"event":"pause","surface":…}` and
  `{"event":"reload","surface":…}`; the command `{"command":"jellyfinPage","usable":false}`.
- New tests on macOS must type-check fast there: one comparison per `#expect`
  (`-Xfrontend -warn-long-expression-type-checking=15` finds slow ones).
- This repository's documents that call Home Control's launch recipe "still to come" are not touched.

## Review focus

What the design implies and a person will meet, each pinned by a test in the task named:

1. **A server named with a path or a trailing slash** (`https://media.example.org/jellyfin/`): the script asks
   `<base>/Sessions`, and the origin still counts as the page's own. Task 3.
2. **Ids written with dashes or capitals** by the server or in jellyfin-web's storage: they compare as one. Task 3.
3. **The page answers after the 2 s are up:** the late answer is dropped, the opening is not held, nothing crashes.
   Task 6.
4. **POWER twice in a row, and POWER just after Home:** one pause for the surface in front, none for the home
   screen. Task 1.
5. **Home Control's link while the sign-in card is up or the page still loads:** nothing is loaded afresh. Tasks 4
   and 5.

## File structure

| File | Change |
|---|---|
| `Sources/MMCHome/HomeHost.swift` | `Event.pause`, `Event.reload`, `Platform.jellyfinPageUsable`; `turnOff`, the display's own sleep, `playbackStarted(in:)`, `openJellyfin()` |
| `Sources/MMCHome/JellyfinPageCheck.swift` (new) | J22 as a pure function |
| `Sources/MMCHome/JellyfinWeb.swift` | `base(of:)`, `sessionScript()`, `sessionArguments(…)`, `sessionCall` |
| `Sources/MMCHome/Resources/jellyfin/session.js` (new) | The question to the server (J23) |
| `Sources/mmc-sim/SimIO.swift`, `SimHome.swift`, `SimCommand.swift` | The two lines, the command, the stand-in page, the help |
| `Sources/MMCMac/ServiceSurface.swift`, `HomeWindow.swift`, `MacApp.swift` | When a load finished, an answer within a time, `pause`, the glue |
| `Tests/MMCHomeTests/PowerTests.swift`, `JellyfinPlaybackTests.swift`, `JellyfinPageTests.swift` (new), `HostHarness.swift`, `JellyfinHostTests.swift` | Host tests |
| `Tests/MMCSimTests/SimHomeTests.swift`, `SimOutputTests.swift` | The simulator |
| `Tests/MMCMacTests/ServiceSurfaceTests.swift` | macOS |
| `Tests/HomeUI/unit/jellyfin-page.test.mjs`, `browser/power.spec.mjs`, `browser/jellyfin.spec.mjs`, `jellyfin-server/session.spec.mjs` (new) | Node and browsers |
| `.github/workflows/ci.yml` | The app check lists `session` |
| The documents under "Documents that change with it" in the design | Task 8 |

---

### Task 1: The screen turning off pauses the surface in front (W12)

**Files:** `Sources/MMCHome/HomeHost.swift`, `Sources/mmc-sim/SimIO.swift`, `Sources/mmc-sim/SimHome.swift`;
tests `Tests/MMCHomeTests/PowerTests.swift`, `Tests/MMCSimTests/SimOutputTests.swift`, `SimHomeTests.swift`.

**Interfaces — produces:**
- `HomeHost.Event.pause(surface: String)`: the screen turns off and this surface, in front, pauses. Description
  `"pause <id>: the screen turns off"`.
- `func pauseLine(surface: String) -> String` in `SimIO.swift`: `{"event":"pause","surface":"<id>"}`.

- [x] **Step 1: failing host tests**, in `HomePowerTests`:
  - `theScreenTurningOffPausesTheSurfaceInFront`: open `youtube`, press `POWER`; the records after the open end
    `.event(.command(.power)), .power(on: false), .event(.pause(surface: "youtube")), .display(.sleep)`.
  - `theIdleTimeAndTheDisplaysOwnSleepPauseItToo`: with `youtube` in front, the idle time up gives
    `.power(on: false), .event(.pause(surface: "youtube")), .display(.sleep)`; in a second host,
    `displayChanged(asleep: true)` gives `.power(on: false), .event(.pause(surface: "youtube"))`.
  - `nothingPausesWithTheHomeScreenOrAHandoffInFront`: `POWER` on the home screen, with `steam` handed over, and
    after `HOME` left `youtube`: no `.pause` among the records. `POWER` twice (off, on), then once more: one
    `.pause` per turning off.
- [x] **Step 2:** run `swift test --filter HomePowerTests`; they fail to compile (`pause` unknown).
- [x] **Step 3:** add the event and its description; in `turnOff()` report it after Home Control heard `off` and
  before `platform.display(.sleep)`; in `handle(.displayChanged)` after the report, when asleep. The surface is
  `feed.state.service`; none, no event. `hostEventLine` prints `pauseLine`.
- [x] **Step 4: simulator tests:** `SimOutputTests`: `hostEventLine(.pause(surface: "jellyfin"))` is
  `{"event":"pause","surface":"jellyfin"}`. `SimHomeServeTests.powerOverASurfacePrintsItsPauseBeforeTheDisplaySleeps`:
  open `youtube`, `POWER`; the `pause` line's index is below the sleep line's.
- [x] **Step 5:** `swift test --filter "HomePowerTests|SimOutputTests|SimHomeServeTests"` passes, then the whole
  `swift test`.
- [x] **Step 6: commit** `feat(host): pause the surface in front when the screen turns off`.

### Task 2: A start in Jellyfin turns the screen on, in front too (J19)

**Files:** `Sources/MMCHome/HomeHost.swift`; test `Tests/MMCHomeTests/JellyfinPlaybackTests.swift`.

- [x] **Step 1: failing tests**, in `JellyfinPlaybackTests`:
  - `withTheScreenOffAStartInJellyfinInFrontTurnsItOn`: open the tile, `POWER`, wait for the sleep,
    `surfaceStartedPlaying("jellyfin")`; `.display(.wake)` follows, Home Control hears `powerOn == true`, and the
    fronts are still the one `.surface(id: "jellyfin", …)`.
  - keep `overJellyfinItsOwnPlaybackChangesNothing` (screen on), and add to it that no `.display(.wake)` is recorded
    before its `POWER`.
- [x] **Step 2:** `swift test --filter JellyfinPlaybackTests`: the new one times out waiting for the wake.
- [x] **Step 3:** in `playbackStarted(in:)`, with Jellyfin in front, `await turnOn()` before `played(in:)`. Bring
  the doc comments of `surfaceStartedPlaying`, `playbackStarted(in:)` and `PowerInput.playbackStarted` in line.
- [x] **Step 4:** the suite passes.
- [x] **Step 5: commit** `fix(host): turn the screen on when playback starts in a Jellyfin that is in front`.

### Task 3: The question to the server (J23)

**Files:** create `Sources/MMCHome/Resources/jellyfin/session.js`; modify `Sources/MMCHome/JellyfinWeb.swift`,
`.github/workflows/ci.yml` (the loop over `setup sign-in signed-in playback` gains `session`); tests
`Tests/HomeUI/unit/jellyfin-page.test.mjs`, `Tests/MMCHomeTests/JellyfinHostTests.swift`.

**Interfaces — produces:**
- `session.js`: an async function expression `(serverUrl, serverId, userId, deviceId) => 'live' | 'none' | 'unknown'`.
- `JellyfinWeb.base(of: JellyfinServer) -> String` (the address without trailing slashes; `start(on:)` and
  `credentialsEntry` use it), `JellyfinWeb.sessionScript() throws -> String`,
  `JellyfinWeb.sessionArguments(server: JellyfinServer, userId: String, deviceId: String) -> [String: String]` with
  the keys `serverUrl`, `serverId`, `userId`, `deviceId`, and `JellyfinWeb.sessionCall = "serverUrl, serverId, userId, deviceId"`.

- [x] **Step 1: failing Node tests** (a page with `localStorage`, `location` and a `fetch` the test answers):
  - a session of the device listed: `live`; the request is
    `GET <base>/Sessions?controllableByUserId=<user>&deviceId=<device>` with
    `Authorization: MediaBrowser Token="<token>"` and `cache: 'no-store'`;
  - an empty list, or only other devices' sessions: `none`; 401 and 403: `none`;
  - 503, a `fetch` that throws, a body that is no list, no entry for this server and user, storage that throws:
    `unknown`;
  - a `serverUrl` whose origin is not `location.origin`: `unknown`, and `fetch` was never called;
  - review focus 1: `serverUrl` `https://media.example.org/jellyfin/` asks
    `https://media.example.org/jellyfin/Sessions?…`;
  - review focus 2: ids with dashes and capitals, in the storage and in the answer, still match;
  - no answer contains the token.
- [x] **Step 2:** `npm run test:unit` in `Tests/HomeUI` fails: no `session.js`.
- [x] **Step 3:** write `session.js`: the entry is found as `signed-in.js` finds it; the token goes percent-encoded
  into the header; `AbortSignal.timeout(1500)`.
- [x] **Step 4:** the Node tests pass.
- [x] **Step 5: failing Swift test** `JellyfinWebTests.theSessionQuestionIsCalledWithTheServerTheUserAndTheDevice`:
  `sessionScript()` starts with its comment and contains `controllableByUserId`; `sessionArguments` for
  `http://jf.local:8096/` has `serverUrl == "http://jf.local:8096"`; `base(of:)` for the four addresses of
  `jellyfinWebIsUnderTheServersBaseURL`. Then the code; `swift test --filter JellyfinWebTests` passes.
- [x] **Step 6: commit** `feat(jellyfin): a page script that asks the server whether the device has a session`.

### Task 4: J22 as a function

**Files:** create `Sources/MMCHome/JellyfinPageCheck.swift`, `Tests/MMCHomeTests/JellyfinPageTests.swift`.

**Interfaces — produces:**

```swift
public enum JellyfinPageCheck {
    public static let settleTime: Duration = .seconds(5)
    public static let answerTime: Duration = .seconds(2)
    public struct Page: Sendable, Equatable {
        public var isLoading: Bool
        public var sinceLoad: Duration?   // since the main frame last finished loading; nil if it never did
        public var url: String?
        public init(isLoading: Bool, sinceLoad: Duration?, url: String?)
    }
    public enum Verdict: Sendable, Equatable { case usable, notUsable, ask }
    public static func verdict(for page: Page, server: JellyfinServer, signedIn: Bool) -> Verdict
    public enum Answer: Sendable, Equatable { case word(String), failed, late }
    public static func isUsable(after answer: Answer) -> Bool
}
```

- [x] **Step 1: failing tests** `JellyfinPageCheckTests`, one row each: loading → `usable` whatever else; finished
  4.9 s ago → `usable`, 5 s ago and on the server → `ask` signed in, `usable` not signed in; no URL, `about:blank`,
  another origin → `notUsable`, signed in or not; `.word("none")` and `.late` are not usable; `.word("live")`,
  `.word("unknown")`, any other word and `.failed` are.
- [x] **Step 2:** fails to compile. **Step 3:** the function. **Step 4:** `swift test --filter JellyfinPageCheckTests`.
- [x] **Step 5: commit** `feat(jellyfin): say when a Jellyfin page can be shown as it was left`.

### Task 5: The host asks before it shows the page as it was (J20, J21, J24)

**Files:** `Sources/MMCHome/HomeHost.swift`, `Sources/mmc-sim/SimIO.swift`, `SimHome.swift`, `SimCommand.swift`;
tests `Tests/MMCHomeTests/HostHarness.swift`, `JellyfinPageTests.swift`, `Tests/MMCSimTests/SimHomeTests.swift`,
`SimOutputTests.swift`.

**Interfaces — produces:**
- `HomeHost.Platform.jellyfinPageUsable: @Sendable (JellyfinServer, JellyfinSignedIn?) async -> Bool`, an optional
  `init` parameter after `jellyfinSignIn`, `{ _, _ in true }` by default. The second argument is the sign-in when it
  is to that server, else nil.
- `HomeHost.Event.reload(surface: String)`, description `"reload <id>: its page is not usable"`.
- `HostHarness.jellyfinPageDead: Flag` and `Record.pageAsked(signedIn: Bool)`.
- `mmc-sim`: `func reloadLine(surface: String) -> String`; `SimInput.jellyfinPage(usable: Bool)`;
  `final class SimJellyfinPage: Sendable { var isUsable: Bool }`, a required parameter `jellyfinPage:` of both
  `makeHost` and `serve`. A `.reload` the host reports makes it usable again.

- [x] **Step 1: failing host tests** `JellyfinPageHostTests`:
  - `aUsablePageIsShownAsItWasFromTheTileAndTheLink`: signed in and kept alive; the tile gives
    `.front(.surface(id: "jellyfin", link: start, resume: true))` and no `.reload`; `HOME`, then `openLink`
    `mmc:jellyfin` from a paired Home Control, the same. `.pageAsked(signedIn: true)` twice.
  - `aPageThatIsNotUsableIsLoadedAfreshAndSaidSoFirst`: `jellyfinPageDead` set; the tile gives
    `.event(.reload(surface: "jellyfin"))` and then `.front(.surface(…, resume: false))`; the same for the link, and
    for a link that finds Jellyfin in front.
  - `thePlatformIsAskedOnlyWhereThePageWouldBeShownAsItWas`: not signed in, the first opening asks nothing and
    loads; the second asks with `signedIn: false`; another server named in between asks nothing and loads; playback
    coming to the front and a link on the server ask nothing.
  - review focus 5: `aPageNotSignedInIsShownAsItIsWhileItsCardIsUp` (usable by default, `resume: true`, the sign-in
    still starts).
- [x] **Step 2:** fails to compile. **Step 3:** the closure, the event, `openJellyfin()`.
- [x] **Step 4: simulator tests:** `reloadLine`; `parseCommand(#"{"command":"jellyfinPage","usable":false}"#)` is
  `.jellyfinPage(usable: false)`, and nil without `usable` or with a string; `SimHomeServeTests.aDeadJellyfinPageIsLoadedAfreshOnce`:
  Home Control names a server, the tile opens Jellyfin, `HOME`, the command, the tile again prints the `reload`
  line before its `front` line; `HOME` and the tile once more print no second `reload`.
- [x] **Step 5:** the code, the help text in `SimCommand`; the whole `swift test` passes.
- [x] **Step 6: commit** `fix(host): load a Jellyfin page afresh when it is opened and has no session`.

### Task 6: The Mac app

**Files:** `Sources/MMCMac/ServiceSurface.swift`, `HomeWindow.swift`, `MacApp.swift`; test
`Tests/MMCMacTests/ServiceSurfaceTests.swift`.

**Interfaces — consumes** Tasks 1, 3, 4 and 5. **Produces:**
- `ServiceSurface.page: JellyfinPageCheck.Page` (`webView.isLoading`, the time since `didFinish`, `webView.url`).
- `ServiceSurface.answer(to function: String, arguments: [String: Any], call: String, within limit: Duration) async -> JellyfinPageCheck.Answer`:
  `.word` for a string, `.failed` for a throw or anything else, `.late` when `limit` passes first; the call then goes
  on unheard.
- `HomeWindow.pause(_ id: String) -> Bool` (discardable): pauses that surface if it is the one in front.
- `MacApp`: reports of `.pause` go to `window.pause` on the main queue, in order with `front`; the platform's
  `jellyfinPageUsable` is `verdict(for:)`, then for `.ask` the script through `answer(to:…)` and
  `isUsable(after:)`. Without a surface, a script or a device id the page counts as usable. The log names the
  verdict and one of the three words, never what a page wrote.

- [x] **Step 1: macOS tests** (they run in CI):
  - `aSurfaceKnowsWhetherItIsLoadingAndWhenItFinished`: fresh, `page` is not loading, `sinceLoad == nil`,
    `url == nil`; after a load, `sinceLoad` is under 5 s and `url` is the page's.
  - `aPagesAnswerComesAsItsWordOrNotAtAll`: `() => 'live'` gives `.word("live")`; `() => 7` and a function that
    throws give `.failed`; `() => new Promise(() => {})` within 0.3 s gives `.late`; review focus 3:
    `() => new Promise((done) => setTimeout(() => done('live'), 600))` within 0.3 s gives `.late`, and a second
    call a second later still answers.
  - `onlyTheSurfaceInFrontIsPaused`: with `youtube` in front, `pause("youtube")` is true, `pause("jellyfin")` and,
    after the home screen came to the front, `pause("youtube")` are false.
- [x] **Step 2:** the code. **Step 3:** type-check the new Mac lines with a stand-in on Linux (the exact lines,
  stubbed types), and read them once more against `callFunction` and `leaveFullScreen(limit:)`.
- [x] **Step 4: commit** `fix(mac): pause the surface in front for the host, and tell it whether Jellyfin's page has a session`.

### Task 7: Browsers

**Files:** `Tests/HomeUI/browser/power.spec.mjs`, `browser/jellyfin.spec.mjs`, create
`Tests/HomeUI/jellyfin-server/session.spec.mjs`.

- [x] **Step 1: `mmc-sim` in a browser:**
  - power: `POWER` over `youtube` prints the `pause` line before the display's `sleep`.
  - Jellyfin: with the screen off and Jellyfin in front, `surfacePlaying` prints the `wake` line and no new
    `front`; a dead page is loaded afresh from the tile (the `reload` line before the second `front`), and the next
    opening prints none.
- [x] **Step 2: against the real server**, in every engine the config names: a signed-in page answers `live`; with
  its `/socket` held shut by `page.routeWebSocket` the server lists no session and the page answers `none`; after
  the hold ends and a fresh load, `live` again; the page is left before the test ends (`leaveJellyfin`).
- [x] **Step 3:** `HOME_UI_BROWSERS=chromium npm run test:browser` and, with the test server running,
  `HOME_UI_BROWSERS=chromium npm run test:jellyfin`.
- [x] **Step 4: commit** `test(home): a paused surface, a woken screen and a Jellyfin page loaded afresh, in a browser`.

### Task 8: Documents

- [x] The design: its Status (built in the same draft pull request), and an "As built" list if anything differs.
- [x] Power design: "Off", the key table's footnote, W1 pointing at W12, its mmc-sim and test lists.
- [x] Jellyfin part 3: "Over Jellyfin itself nothing changes", J15, mmc-sim, tests, pointing at J19 to J24.
- [x] Jellyfin part 1 (lines on "resumes as it was left"), the design's §9.7 and §12.1, the README (power, the
  Jellyfin tile, `mmc-sim`'s lines and commands).
- [x] **Commit** `docs: bring the power and Jellyfin designs and the README in line with the pause and the fresh load`.

### Task 9: The whole, and the pull request

- [x] `swift build --build-tests` with `-Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=15` shows no
  new slow expression in the tests added here. On a busy machine with 4 cores none took longer than 60 ms; the slowest
  that was there before took 184 ms.
- [x] `swift test`, `npm test` (Chromium) and `npm run test:jellyfin` (Chromium) are green.
- [x] `git log --no-merges --format=%s origin/main..HEAD | scripts/check-commits.sh`.
- [x] Push the branch, open the pull request (60), read macOS and WebKit CI, fix what they find.
