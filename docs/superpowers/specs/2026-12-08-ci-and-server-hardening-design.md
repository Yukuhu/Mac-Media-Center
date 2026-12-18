# CI on Linux and macOS, and hardening the control server

**Status:** approved by the owner on 2026-12-08; two details refined while planning (marked *refined*); built, and
merged on 2026-12-08 as pull request 1. Builds on the [design](2026-12-06-mac-media-center-design.md) and on the open
items in [the plan 1b carry-over](../plans/2026-12-07-plan-1b-carry-over.md).

## Why now

There is no Mac yet, so Phase 0 (the hardware test) waits. Two things don't need one. The repository is public, so
GitHub's macOS runners can build and test the package; that closes "the Darwin build is unverified". And the server
the Mac app will reuse unchanged (`MMCServer`, `ControlHub`) still has the gaps the reviews found. On a LAN appliance,
one misbehaving device must not be able to lock Home Control out. Both are testable here, on Linux and in CI.

## Goals

- Every push and pull request builds and tests the package on Linux and on macOS.
- No single device on the LAN can exhaust the server's memory or file descriptors, or keep Home Control out for long.
- The Mac notices a Home Control that vanished without closing its connection.
- Two Home Controls paired with one Mac no longer evict each other every second.
- A pairing that fails on the Mac's side says so in Home Control's Setup.
- Secrets stay out of default descriptions, and identity and pairing files survive a crash.

**Non-goals:** the macOS app itself, Phase 0, the protocol for later phases (rows, Jellyfin), packaging and signing,
and Home Control's own open Mac items (they belong to Home Control).

## Decisions

### CI

- One GitHub Actions workflow (`ci.yml`) on pushes to `main` and on pull requests, with two jobs:
  - `linux`: `ubuntu-24.04`, whose image includes Swift 6.4.3;
  - `macos`: `macos-26` (Apple silicon), with Xcode 26.6's Swift.

  Each job runs `swift build --build-tests` and then `swift test`. Third-party actions are pinned by commit SHA, the
  workflow token is read-only, and a newer push cancels an older run of the same branch.
- The README gets a CI badge. The cross-repository end-to-end run stays local: it needs a Home Control build.

### Server limits [designer's call; all values configurable through a `ControlServer.Limits` value]

| Gap | Decision |
|---|---|
| Slow or idle sockets before a WebSocket exists | The TLS handshake and HTTP upgrade must finish within **10 s** of accepting the connection, or it is closed. |
| Upgraded but silent | The first `hello` must arrive within **10 s** of the upgrade, or the hub closes the connection (normal closure, reason `timeout`; *refined*: the hub enforces it, so it is a `ControlHub` setting, not a server limit). A `ping` before `hello` does not count. A pairing prompt may then stay open for as long as it lasts. |
| Too many sockets | At most **16** open connections in total and **4** per peer address. Beyond that, a new connection is closed at once. Home Control needs at most 3 (pairing, control, an overlapping restart). |
| Inbound flood | At most **64** messages may wait for the hub on one connection. Beyond that, the connection is closed (1008, `overloaded`). |
| Inbound flood by size, and across reconnects (*added after the final review*) | At most **4 MiB** of messages may wait for the hub on one connection, counted as UTF-8 from arrival until the hub has handled them; beyond that, the connection is closed (1008, `overloaded`). A connection keeps its slot until both its socket has closed and the hub has heard `closed` for it, so the caps also bound the messages still waiting on closed connections and the sockets still closing (*corrected after the re-review*: the slot first came back once the hub had heard `closed`, while a server-side close could keep the socket open for up to twice the TLS close wait). |
| A peer that stops reading | Outbound writes use a write-buffer high-water mark of **1 MiB**. A send while the channel is not writable closes the connection (1008, `overloaded`). |
| A Home Control that vanished | The server sends a WebSocket **ping every 20 s**. A connection that has sent no frame at all (text, ping or pong) for **60 s** is closed (1001, `timeout`). Home Control's own `ping` every 15 s counts, and its JDK WebSocket answers WebSocket pings by itself, so a live Home Control never trips it. |
| Quitting takes 5 s with a connected peer | The TLS close waits at most **1 s** for the peer's close_notify. |
| `stop()` and `start()` | `stop()` returns only after the hub has heard `closed` for every connection. `start()` refuses to start twice before it binds. |
| RFC 6455 | Invalid UTF-8 in a text message closes with **1007**. Close reasons are cut to **123 bytes** at a UTF-8 boundary. A peer's close code is echoed only if it is valid to send; otherwise the server answers 1002. |

### Protocol behaviour (the protocol README is updated; wire format otherwise unchanged)

- **One control connection, no eviction loop.**
  - A `hello` carrying the client key of the connection that is already welcomed replaces it. This keeps "a restarted
    Home Control takes over at once".
  - A `hello` with a *different* paired key, while a connection is welcomed, gets `rejected {inUse}` (*refined*: a new
    reason code, because `busy`'s text is about a pairing prompt), with the reason "Another Home Control is connected to
    this Mac". Home Control already retries on any refusal other than `unpaired`, so it gets in once the first
    connection closes. If the first one simply vanished, that happens within the idle timeout plus up to one ping
    interval (about 80 s with the defaults, since the idle check runs only at a ping), plus Home Control's retry
    backoff of up to 5 s: about 85 s in all (*corrected after the final review*).
- **Pairing that fails on the Mac.** If the pairing store fails after the user pressed OK, the Mac sends
  `rejected {failed}`, with the reason "The Mac could not save the pairing". This is a new reason code and needs a new
  fixture, `rejected-failed.json` (and `rejected-in-use.json` for `inUse`). Home Control already maps unknown codes to "The Mac refused the pairing: <reason>;
  try again". Its copy of the fixtures gets the new files, in a small Home Control pull request with tests.
- The README documents the server's WebSocket pings, the hello timeout and the limits as **informational**. Home
  Control must not depend on the exact values.

### Secrecy and durability

- The default descriptions and mirrors of `Outbound.paired`, `Inbound.openLink` and `ControlEvent.openLink` hide the
  client key and the link's query, as `Hello` already does. The `.ignored` payload is cut to 64 characters.
- Pairing store and identity files:
  - Temporary files are created with mode 0600 from the start.
  - Each file is fsync'd before the rename, and its directory after it.
  - A temporary file is removed when a save fails.
- **Identity:** if exactly one of `identity-key.pem` and `identity-cert.pem` exists, loading fails with a clear error,
  instead of quietly making a new identity that would unpair every Home Control.

### Simulator and end-to-end run

- `mmc-sim` gains `--host` (default `127.0.0.1`, so it is no longer reachable from the LAN by default) and the server
  limits needed for testing: `--ping-interval` and `--idle-timeout`.
- The end-to-end script runs the simulator with a short ping interval. It checks that Home Control stays connected
  across several server pings, which proves Home Control's JDK WebSocket answers them. *Refined:* the refusal of a
  second Home Control is proven by the server tests and Home Control's own tests instead, since a second Home Control
  process in the script would cost more than it proves.

## Left to the plan

How each limit is implemented in SwiftNIO (idle-state handler, channel options, per-address counting), the exact
tests, the order of tasks, and the small Home Control pull request.
