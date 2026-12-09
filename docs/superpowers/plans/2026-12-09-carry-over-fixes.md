# Plan: the carry-over fixes before the Mac app

**Goal:** close the items of [the plan 1b carry-over](2026-12-07-plan-1b-carry-over.md) that are in this repository,
can be fixed or tested on Linux, and matter to the code the Mac app inherits. The macOS job in CI builds and tests the
rest of the package as before.

**Rules:** as in the earlier plans. Test first, every wait bounded at 5 s, no bare sleeps in Swift tests,
Conventional Commits, no change to protocol v1's wire format. Each item ends with its tests passing.

## In this plan

### Protocol core

1. **Redact a link's userinfo and fragment, not only its query.** `LinkRedaction.redacted` keeps a link's scheme,
   host and path. It writes `…@` for userinfo, `?…` for a query and `#…` for a fragment. Its callers are the
   descriptions and mirrors of `Inbound.openLink` and `ControlEvent.openLink`, and `mmc-sim`'s `openLink` and `open`
   lines. They need no change.
2. **Report a pairing store that cannot be read.**
   - A failing `isPaired` turns Home Control away with `error`, and now also sends `ControlEvent.storeFailed(host:)`.
   - `mmc-sim` prints it, and the overlay shows a toast telling the user to restart the Mac Media Center, as the
     carry-over asks: "the app has to show the failure and offer a restart".
3. **One rule for booleans in JSON.** `JSONNumber.isBoolean` in `MMCProtocol` is the one place that tells a JSON
   boolean from a number: both internal type codes a boolean may carry ("c" and "B"). `Codec` uses it, and so do the
   tests' two JSON trees, so a `ping` with `"id": true` or a `hello` with `"protocol": true` can never read as a
   number.
4. **Flush the drive's cache on macOS.** On Darwin, `SafeFile` asks for `F_FULLFSYNC` on the file and on its
   directory, and falls back to `fsync` where the file system refuses it. Linux is unchanged.

### Tests the carry-over lists

5. **Codec:**
   - `{"type":7}`;
   - a `hello` with no `hc`, `features`, `deviceName` or `protocol`;
   - an empty `deviceName`, and `features` that are not strings;
   - `protocol` absent, `1.0`, `true` and `"1"`;
   - a deeply nested message, which must be ignored without a crash;
   - the encoding test compared as JSON trees, with its slash check kept on the text.
6. **Hub:**
   - the `paired` phase pinned: a connection that has just paired gets nothing more, not even a welcome;
   - the unknown-key test checks the prompter directly;
   - the prompt-withdrawal test puts the late answer before its assertions, and waits for exactly what it checks.
7. **Server:**
   - a message of exactly 1 MiB is welcomed;
   - fragments that add up to more than 1 MiB, and too many fragments, are closed;
   - a connection dropped without a close frame reaches the hub as `closed`;
   - a 404 is followed by the connection's close.

### Simulator

8. **Commands by name first.** `{"command":"quit","power":1}` quits: a command that takes no fields ignores any it is
   sent. A command that does take fields is still read strictly.
9. **Bounded input lines.** A line longer than 64 KiB is dropped with one error line. Only the new bytes are searched
   for the end of a line.
10. **A read error is not the end of input.** It prints an error line, and `mmc-sim` exits with a failure status, not
    0.
11. **Tests:**
    - the line reader no longer leaks its pipe's write end when it times out;
    - `--pairing ignore` waits its `--prompt-timeout` before it answers.

### CI

12. **A run on `main` is never cancelled.** `cancel-in-progress` applies to pull requests only, so every push to
    `main` keeps its result.

### The carry-over list

13. The carry-over list drops what this plan fixes and keeps the rest, with the reason it stays.

## Not in this plan, and why

- **The scripts' items** (`check-fixtures.sh`, `e2e-home-control.sh`). They need a Home Control checkout and Java to
  run and check, which this session does not have.
- **Home Control's side.** That is another repository.
- **The design questions on the server's limits:** a smaller limit before `welcome`, slots per /64, the total cap,
  read activity on a partial frame. They change behaviour Home Control sees and want the owner's call.
- **The identity's write order on a crash**, the directory-flush failure after a rename, and the prompt slot freed on
  cancel. They are robustness work whose test needs a crash or a failing disk, better done with the Mac app's own
  store.
- **`@testable` in tests** (a broad change across every suite), `--version`, `mmc-sim --host` names, and the
  unpinned toolchains. They are owner calls or need the runner images.
