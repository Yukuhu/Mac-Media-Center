# Mac app hardening: the carry-over items the Mac app inherits

**Status:** proposed, and built in the same draft pull request, for the owner to review.
Builds on the [design](2026-12-06-mac-media-center-design.md), on [the Mac app shell](2026-12-09-mac-app-shell-design.md)
and on [the carry-over list](../plans/2026-12-07-plan-1b-carry-over.md), whose items this closes.
Everything marked **[designer's call]** may still be changed.

## Why now

Phase 1's features are in. The carry-over list still names work that was left for "the Mac app's own code": an
unreadable pairings file asks for a restart that nothing offers, the server's sockets count against a GUI app's
open-file limit, and two writes can leave the disk and the app disagreeing after a crash or a failed flush.

## Goals

- When this Mac's pairings cannot be read, the TV says so and offers a restart that the local remote can choose.
- A flood of connections does not run the app out of file descriptors at a GUI app's default limit.
- A crash while the TLS identity is first written no longer leaves a key without its certificate, which every later
  start refuses.
- After a failed save, the pairings in memory are the pairings on disk.
- macOS CI builds without warnings.

## Scope

**In:**

- the restart offer: the home state, the home page (status, notice, Settings), the host, mmc-sim and the Mac app;
- the open-file limit, in the Mac app and in mmc-sim;
- writing the identity, and finishing a creation a crash cut short;
- the pairing store's memory after a late failure;
- the warning in `MacOutputVolume.swift`.

**Out:**

- **A smaller message size before `welcome`.** The owner decided to keep `/hc` exactly as it is: the 1 MiB maximum is
  part of protocol v1. The carry-over list keeps the item, with that reason.
- The server's other limits (slots per address, partial frames counting as activity): they change what Home Control
  sees, and stay on the carry-over list.
- Recovering the pairings themselves. A restart reads the file again, which is all the store can do: a file that still
  cannot be read after it needs the owner (its permissions, the disk).

## The restart offer [designer's call]

Today the hub turns a paired Home Control away when `pairings.json` cannot be read (`ControlEvent.storeFailed`), and the
overlay shows a toast that says "Restart Mac Media Center". Nothing on the TV can restart it, and Home Control's remote
cannot reach the Mac meanwhile: only the local remote can.

- **The state.** `HomeState.storeFailed` (the bridge's `storeFailed`, a boolean) is true from the first sign that the
  pairings cannot be read, and stays true until the app restarts, because the store does too:
  - at start, when the store cannot say whether anything is paired (the Mac app and mmc-sim already treat that as
    paired);
  - on the hub's `storeFailed` event.
- **The home page:**
  - the top bar's status says "Pairings can't be read", with the red dot of "not reachable", whatever the link;
  - the notice that says Home Control is not reachable says instead that this Mac's pairings can't be read, and that
    Mac Media Center restarts from Settings;
  - Settings' Home Control section shows the same status, and its button is "Restart Mac Media Center" in place of
    Unpair (which cannot work either: the store refuses every change).
- **OK on Restart** sends `{"type":"restart"}` at once, without a confirmation: a restart loses nothing a confirmation
  would protect, and the page is on Settings, so nothing plays.
- **The host** takes `restart` from the home page only, and only while `storeFailed` is true; otherwise it ignores it, as
  it ignores any message the page should not send. It reports `restart`, and the platform restarts:
  - the Mac app starts a small script that waits for the app to quit and opens it again (`RelaunchScript`, next to the
    update's `InstallScript`, taking everything as arguments), then quits as Cmd-Q would, so Home Control sees its
    connection close;
  - mmc-sim prints `{"event":"restart"}` and keeps running: it cannot start itself again, and its tests only need to
    see the request.
- **The toast** says where to restart: "This Mac's pairings can't be read. Restart Mac Media Center from Settings."

## The open-file limit [designer's call]

A GUI app's soft limit on open files is often 256. Each connection is one descriptor until the server has closed it,
and a peer that cycles connections faster than they close could use them up; the server then cannot accept anything,
Home Control's reconnect included.

At start, before the server binds, the app raises its soft limit to 4096, or to the hard limit when that is lower. It
never lowers it. The new limit (or the failure to raise it, which the app survives) is logged. mmc-sim does the same.
The helper lives in MMCServer and uses only `getrlimit` and `setrlimit`, which Linux has too.

## Writing the TLS identity

`TLSIdentity.create` writes the key with `SafeFile`, then the certificate. A crash between the two leaves the key alone,
and every later start refuses it as `Incomplete`, because a lone file might be what is left of an identity Home Control
has pinned.

- **Both files are written before either is renamed.** `SafeFile` gets the two halves of `writeOwnerOnly`: `stage`
  (write `<file>.tmp`, mode 0600, flushed) and `moveStaged` (rename it over the file), and `flushDirectory`. The identity
  stages the key and the certificate, renames the key, renames the certificate, and flushes the directory once.
- **A creation cut short is finished.** A crash between the two renames leaves the key, and the certificate staged next
  to it. At the next start, a key without a certificate but with a staged certificate whose public key is the key's
  public key is that creation: the staged certificate is renamed into place, and the identity loads. This identity was
  never served, so finishing it cannot change a pinned fingerprint. A staged certificate for another key, or one that
  cannot be read, changes nothing: the start refuses the identity as `Incomplete`, as today.
- A failure while creating still removes every file the creation wrote, staged ones included.

## The pairing store after a late failure

`SafeFile.writeOwnerOnly` renames the new file into place, then flushes the directory. When that flush fails, the file on
disk has already changed, but the store throws and keeps the old pairings in memory: after a failed `unpairAll`, a Home
Control that is unpaired on disk is still welcomed until the app restarts.

- `SafeFile` throws `DirectoryNotFlushed` when the rename was done and only the directory's flush failed.
- The store then takes the new pairings into memory as well, and still throws: the change is on disk but may not survive
  a power cut, and the caller says the save failed (pairing: Home Control is told `failed`; Unpair: the toast for a
  failed unpair). Memory and disk agree either way.

## The volume warning

macOS CI warns twice in `MacOutputVolume.swift`: the generic `read` and `write` pass `&value` of a generic type as a raw
pointer, which the compiler cannot prove holds no object reference. The type is constrained to `BitwiseCopyable` (the
app reads and writes `Float32` and `UInt32`), and the bytes are passed explicitly with `withUnsafeBytes` and
`withUnsafeMutableBytes`.

## Tests

- **MMCProtocolTests:**
  - `stage` leaves the file untouched and the staged file complete, mode 0600; `moveStaged` puts it in place;
  - a directory flush that fails after the rename throws `DirectoryNotFlushed`, and the file has the new content;
  - the store, given a save that throws `DirectoryNotFlushed` after writing: the new pairings are in memory (pairing and
    unpairing); given one that fails before the rename: the old ones.
- **MMCServerTests:**
  - an identity whose certificate was staged but not renamed loads, with the fingerprint of that certificate;
  - a staged certificate for another key, or a staged file that is not a certificate, is still `Incomplete`, and
    nothing is written;
  - a failed creation leaves no staged file;
  - the open-file limit: raised to the target when the hard limit allows, never lowered.
- **MMCHomeTests:** `storeFailed` in the state and the bridge; the hub's event sets it; `restart` is accepted from the
  home page only, and acted on only while `storeFailed`.
- **MMCUpdateTests:** `RelaunchScript` waits for the process to end and opens the app, its path passed as it is. Its
  giving up after a minute is not tested, as `InstallScript`'s is not: the test would take a minute.
- **Node:** the link view, Settings' rows and action, and both languages' strings.
- **Browser (WebKit and Chromium), with mmc-sim's unreadable pairings:** the status, the notice and Settings show the
  failure from the start; OK on Restart prints `restart`; with readable pairings, a `restart` from the page does nothing.
- **MMCMacTests (macOS):** the relaunch's arguments for an app bundle, none for a build run from its folder, and the
  app raising its limit.

## Checked by hand on a Mac

1. With `pairings.json` made unreadable (`chmod 000`), the home screen says the pairings can't be read; Settings'
   Restart quits the app and opens it again. With the file readable again, Home Control connects.
2. `launchctl limit maxfiles` at its default, the app's log shows the raised limit.
