# First-run setup on the TV

**Status:** built, and merged on 2026-12-10 as pull request 17. Its open questions for the owner are settled: the end
lists the answers under "Settled by the owner".
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), §17 above all, on
[the local remote](2026-12-09-local-remote-design.md), [Settings](2026-12-09-settings-and-keyboard-design.md),
[the pairing prompt](2026-12-09-pairing-prompt-design.md) and [the Steam handoff](2026-12-09-steam-handoff-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Phase 1 is in. Before the Mac goes under the TV for good, someone has to:
- check that a remote is there to drive it;
- tell Home Control its address;
- set macOS up so that the Mac stays reachable;
- make the app start by itself.

Today that knowledge is spread over the README and the design. §17 puts it in a wizard on the TV, run once while a
keyboard and mouse are still attached.

## Goals

- On its first start the app shows the setup on the TV, not the home screen. Settings can start it again: "Run setup
  again" sits next to the Home Control button, so that Settings still fits on one screen at 1080p.
- Every step can be done with the remote or the keyboard. A step that checks something says what it found and what to
  change, and where in System Settings.
- The setup cannot finish until every button the MMC needs has been pressed on a local remote (D16).
- When setup finishes, the app starts at login and is restarted by macOS if it stops unexpectedly, unless the user
  turned that off.
- `/hc` is unchanged. Pairing during setup uses the existing prompt.

## Scope

**In** (§17's steps, in its order where it has one):

0. The local remote: a test of every button.
1. The language, the network, the Mac's address, and the firewall.
2. Power and login: what the MMC can read, and guidance for the rest.
3. Start at login, with a watchdog.
4. The display.
5. Pairing with Home Control.
8. The end: unplug the keyboard and mouse.

**Out:**
- **Jellyfin (step 6) and the services' sign-ins (step 7)** come with their phases. Until then, the end of setup says
  services are signed into from their tiles.
- **Changing macOS settings.** The MMC cannot: it reads what it can and says where to change the rest.
- **Showing the firewall's dialog on purpose.** The server listens from the app's start, so macOS asks then, before the
  setup shows. The setup reads whether the app is allowed.
- **"Require password after screen saver or display off"**, which no public interface reads without an administrator.
  The setup explains it but does not check it.
- **Telling a keyboard from a keyboard-class remote.** Both arrive as keyboard keys. The test asks the user to press
  the buttons on the remote they will keep.
- **The wording per macOS release** (§17): the setup names the System Settings panes as macOS 15 to 27 name them. Where
  27.3 renames one, both names are given.

## The steps [designer's call]

One full-screen layer on the home page, above Settings, with a step title, its body, and Back and Next buttons. The
home page's own Home does not close it. In order:

1. **Welcome.** "Welcome to Mac Media Center", the language choice (English, Deutsch; the existing `setLanguage`), and
   Next.
2. **Your remote.** The buttons the MMC needs, drawn as a grid: Up, Down, Left, Right, OK, Back, Home. Each lights up
   when it is pressed on a local remote: the Mac's keyboard, a keyboard-class remote, a game controller, or the media
   keys. Menu, Play/Pause and the volume keys show too and light up, but are not required.
   - While this page is in front, the local keys only light buttons: Back does not go back, and Home does not go home.
     Home Control's keys do nothing. A film or an app opened from Home Control comes over the page and takes the keys
     as always; Home brings the page back, and the test goes on where it was.
   - When every required button has lit up, the step says so, and OK goes on.
   - It also says how the screen comes back from Steam (§11.4): with the remote's Home key when Home came from a
     keyboard-class source, and with the controller's Home button, held, when it came from a controller.
3. **Network.** This Mac's address, and the advice to reserve it in the router (§9.3). No address: "This Mac is not
   on a network. Connect it, then check again." The firewall: off; on, and Mac Media Center may accept incoming
   connections; on, and it is blocked, with where to allow it (System Settings › Network › Firewall › Options).
4. **Power and login.** Each row says what the MMC found and what to set:
   - automatic login: on or off, and that FileVault and Apple Account passwords prevent it (§6.5);
   - FileVault: on or off;
   - "Prevent automatic sleeping when the display is off": on or off;
   - starting up after a power failure: on or off, with the smart-plug advice (§9.7);
   - "Require password after screen saver or display off": explained, not checked.
   A "Check again" button reads everything again, so the user can change a setting and see it.
5. **Start at login.** A choice, on by default: "Open Mac Media Center at login, and restart it if it stops". The
   choice takes effect at the end (below).
6. **Display.** The displays: one (good) or more; the main one's resolution (3840 × 2160 or more, good) and refresh rate
   (60 Hz or more, good); HDR on or off. Each with what to change in System Settings › Displays, and "Check again".
7. **Home Control.** This Mac's address, and "Open Setup in Home Control and add this Mac by its address". Then "Home
   Control is paired" once it is, or "You can pair later from Settings". Pairing runs as always: the prompt shows in
   the overlay, above the setup.
8. **Done.** "Unplug the keyboard and mouse. From now on, the remote and Home Control are enough." Finish ends the
   setup, takes the start-at-login choice, and shows the home screen.

Back goes to the previous step everywhere but on the remote step, where Back is a button under test. Next is always
there, except on the remote step, until its test is complete. The checks are a guide, not a gate.

## The state and the host

**`HomeState.setup`** (the bridge's `setup`, an object or null) holds:
- the step;
- the buttons pressed so far, and where Home came from;
- the checks, as last read;
- the start-at-login choice.

The Mac app starts with it set when the setup has not been finished. mmc-sim starts with it set with `--setup`.

**The home page's messages,** `{"type":"setup","action":…}`, are taken from the home page only:
- `start` (Settings' "Run setup again"), `next`, `back`, `check`, `finish`;
- `startAtLogin` with `"on":true|false`.

The host takes only what the current step offers, and ignores everything else, as it ignores any message the page
should not send. The language goes through the existing `setLanguage`.

**On the remote step,** while its page is in front (no surface, and no app handed over to), the host takes local keys
(`HomeHost.key(_:from:)`, which now names the source: `keyboard`, `controller` or `mediaKeys`) for the test:
- a key lights its button;
- OK goes on once the test is complete;
- nothing reaches the router but a key let go, which ends the repeat of one held since before the page was in front.

Home Control's keys are dropped meanwhile.

**The checks** come from a new platform hook, `setupChecks`, run when a checking step shows and on "Check again".
Each check may be unknown (mmc-sim, or a read that failed), and then shows as "could not be checked". The Mac's address
is read again with them, through a hook of its own (`address`), and as Settings opens: a Mac connected during the setup
finds its network with "Check again". mmc-sim has no such hook and keeps the address it started with.

**Finish** sets `setup` to nil and reports `setupFinished(startAtLogin:)`. The platform keeps the setup as finished, and
acts on the choice.

## Start at login and the watchdog [designer's call]

A launchd agent inside the app does both jobs: `Contents/Library/LaunchAgents/io.github.mac-media-center.app.agent.plist`,
registered with `SMAppService.agent(plistName:)`. It holds:
- `RunAtLoad` (at login);
- `KeepAlive` with `SuccessfulExit` false (again after a crash, not after Quit);
- `BundleProgram` `Contents/MacOS/MacMediaCenter`;
- `AssociatedBundleIdentifiers`;
- `LimitLoadToSessionType` `Aqua` and `ProcessType` `Interactive`.

Only an instance that launchd started is watched. So:
- **Handing over to launchd.** An instance that launchd did not start, while the agent is enabled, asks launchd to
  start the agent (`launchctl kickstart gui/<uid>/<label>`) and quits before it shows anything. That covers opening the
  app from Finder, an update's relaunch, and the restart for unreadable pairings. launchd's instance is recognised by
  `XPC_SERVICE_NAME`, which launchd sets to the job's label.
- **The port.** An instance that finds port 47800 (protocol v1's) taken tries again for up to 10 s before it reports
  the port as taken. The instance handing over may still hold it.
- **At Finish:** with start at login chosen, the app registers the agent and hands over: launchd's instance starts
  with the setup finished. An agent enabled already is not registered again: Apple documents that registering an
  agent registered already fails (`kSMErrorAlreadyRegistered`) **[builder]**. If launchd does not start the agent, the
  log says so and the app goes on unwatched, as at launch. If the registration needs approval, also when registering
  failed because the app was switched off in Login Items, the app opens System Settings › General › Login Items (the
  keyboard and mouse are still attached), and goes on unwatched until the next login. Without start at login, the app
  unregisters the agent if it was registered.
- **At Finish in launchd's own instance** (Settings' "Run setup again"): with start at login chosen, the agent is
  enabled already, so the app keeps running, and the log says it already is launchd's instance. Only an instance that
  launchd did not start hands over: launchd does not restart a clean exit, so quitting would leave the TV without the
  app **[owner, 2026-12-12]**. What unregistering the agent does to the instance launchd runs is not known yet (check 9
  below).
- **The scripts that outlive the app,** an update's install and the restart's relaunch. When a job exits, launchd kills
  what is left in its process group, unless the plist sets `AbandonProcessGroup`. The agent does not set it, because
  Foundation's `Process` starts each script in a process group of its own **[builder]**. That was measured on Linux,
  and swift-corelibs-foundation's change that made it so (`faef552`) says it matches Darwin. Check 8 below confirms it
  on a Mac.
- `scripts/build-app.sh` puts the agent's plist into the bundle, and `plutil -lint` checks it.

## mmc-sim

- `--setup` starts in the setup.
- The checks are unknown, except the address, which the host knows.
- `{"command":"controller",…}` and `{"command":"media",…}` light buttons as on the Mac. A new
  `{"command":"localKey","key":"DPAD_UP"}` stands in for a keyboard-class remote's key, with the fields of `key`.
  `key` stays Home Control's, and does not count.
- It prints:
  - `{"event":"setup","step":"remote"}` at each step;
  - `{"event":"setupFinished","startAtLogin":true}` at the end.

## Tests

- **MMCHomeTests:**
  - the steps' order, Back and Next, and what each step takes;
  - the remote test: required and optional buttons, OK only when complete, Home's source, and Home Control's keys
    dropped; under a surface or an app handed over to it takes no key, and Home brings it back;
  - the checks hook on entering a checking step and on `check`;
  - the address read again on `check` and as Settings opens: found, changed and gone;
  - Finish and its report, and `start` from Settings;
  - the bridge's `setup` and the page messages.
- **Portable parsers** (MMCHome, tested on Linux with captured output):
  - `pmset -g` for `sleep` and `autorestart`;
  - `socketfilterfw`'s global state and the app's state;
  - the login window's `autoLoginUser`;
  - `fdesetup isactive`;
  - the display's verdicts from its numbers.
- **MMCSimTests:** `--setup`, `localKey`, and the setup lines.
- **Node:** the setup's rows, focus and actions per step, and both languages' strings.
- **Browser (WebKit and Chromium), with mmc-sim:** every step from Welcome to Finish with the keyboard and mmc-sim's
  local keys, Back, the remote test refusing OK until complete, pairing during setup, German, and "Run setup again".
- **MMCMacTests (macOS):**
  - the agent's plist in a built app;
  - the handover's decision at launch (whose instance, which status);
  - the decision at the setup's end, once the agent is registered: another instance hands over, launchd's own keeps
    running, an agent that needs approval opens Login Items, and one not registered runs unwatched. What `apply`
    then does with it, registering and asking launchd, is checked by hand (4 to 7 below);
  - the port retry's bound;
  - quitting by itself, from a block of the main queue and from a main-actor task: the reply AppKit waits for comes,
    with a stand-in for AppKit's wait. That the app itself quits is checked by hand (4 and 8 below);
  - the checks running against the real Mac without failing.

## Checked by hand on a Mac

1. A first start shows the setup. Every step works with a game controller alone, and with a keyboard-class remote
   alone.
2. Without a network, the network step says so, and "Check again" shows the address once the Mac is connected. With the
   firewall on, the step says whether the app is allowed, and allowing it in System Settings shows after "Check again".
3. The power and display steps match System Settings, and change with it after "Check again".
4. Finish with start at login: the app quits by itself within a few seconds and comes back once, under launchd, with no
   alert that the port is taken; `pgrep -x MacMediaCenter` then lists one process. After `kill -9`, it comes back. After
   Quit, it does not. After logging out and in, it starts.
5. Opening the app from Finder while the agent is enabled hands over to launchd without a second window.
6. Settings › Run setup again works, and Finish without start at login removes the agent.
7. Under launchd (after 4), Settings › Run setup again, then Finish with start at login: the app keeps running, and the
   log says it already is launchd's instance.
8. Under launchd, an update installs and the app comes back, as launchd's instance again
   (`launchctl print gui/$(id -u)/io.github.mac-media-center.app.agent` shows its process). The same for Settings'
   restart while the pairings cannot be read. If the app quits and does not come back, launchd killed the script with
   the app, and the agent needs `AbandonProcessGroup`. If the old process is still there a minute later, it hung as it
   quit.
9. Under launchd, Settings › Run setup again, then Finish without start at login. Look for whether the app quits or is
   stopped as the agent is unregistered, and whether anything opens it again. Until this is known, turning start at
   login off may leave the TV without the app until it is opened by hand.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| S1 | The setup is a layer of the home page, not a separate window |
| S2 | The required buttons are Up, Down, Left, Right, OK, Back, Home; Menu, Play/Pause and volume are shown but optional |
| S3 | During the remote test, while its page is in front, local keys only light buttons, and Home Control's keys are dropped |
| S4 | The checks guide and never block, except the remote test |
| S5 | One launchd agent gives both start at login and the watchdog; other instances hand over to it |
| S6 | The setup's end reports the start-at-login choice; the platform registers or unregisters the agent |
| S7 | An existing installation shows the setup once after this update, because it has never finished it |

## Settled by the owner

1. An existing installation shows the setup once, even when it is already paired (S7 stays).
2. The watchdog stays: with start at login on, the app comes back after a crash.
