# Mac Media Center

Mac Media Center (MMC) will turn a Mac mini on a TV into a full-screen, remote-controlled media center in the style of
Steam Big Picture or Google TV, for Jellyfin, YouTube, Prime Video, DAZN and other streaming services. It is controlled
entirely through [Home Control](https://github.com/Yukuhu/home-control), an open-source home-automation app: Home
Control pairs with the Mac over an encrypted, authenticated WebSocket connection, sends it remote keys and links, shows
what it is playing and, later, supplies the rows of its home screen. It is meant for Home Control households that do
not have an NVIDIA Shield.

> **Status: pre-alpha.** Only the protocol core and a Linux simulator exist. There is no Mac app yet, and the package
> has not been built on macOS. Protocol v1 may still change until the first release. Do not rely on it for anything
> that matters.

## What is in this repository

| Path | What it is |
|---|---|
| [`Sources/MMCProtocol`](Sources/MMCProtocol) | The protocol core without networking: a tolerant codec for protocol v1, `ControlHub` (pairing prompts, one control connection, pings, state) and a file-backed pairing store |
| [`Sources/MMCServer`](Sources/MMCServer) | The wss server (SwiftNIO) with a self-signed TLS identity that is created on first run and kept |
| [`Sources/mmc-sim`](Sources/mmc-sim) | `mmc-sim`, a command-line stand-in for the future macOS app, used for testing on Linux |
| [`docs/protocol/v1`](docs/protocol/v1/README.md) | The Home Control ⇄ MMC protocol, version 1, and its JSON fixtures |
| [`docs/superpowers/specs`](docs/superpowers/specs/2026-12-06-mac-media-center-design.md) | The design of the whole project: the Mac app, services, Jellyfin, the Home Control changes, security, delivery phases |
| [`docs/superpowers/plans`](docs/superpowers/plans) | Implementation plans: the protocol core and simulator (done), and what the Mac app inherits |
| [`docs/research`](docs/research/README.md) | The research notes the design cites |
| [`docs/design/home-layout.html`](docs/design/home-layout.html) | The chosen home-screen mockup |
| [`scripts`](scripts) | The fixture check and the end-to-end run against Home Control |

## Build and test

You need Swift 6.2 or later. On Linux, install it with [swiftly](https://www.swift.org/install/linux/). The package is
built and tested on Linux (Swift 6.4.3). It declares macOS 15 as its minimum, but it has not been built on macOS yet.

```sh
swift build
swift test
```

## Run the simulator

`mmc-sim` runs the real control server and protocol core, with a simulated user who answers pairing prompts. Home
Control v0.22.0 or later pairs with it and controls it as it will the Mac app, once its Mac module is switched on
(`home-control.mac.enabled=true`; it is off by default until the first MMC release).

```sh
swift run mmc-sim --data-dir data
```

| Option | Default | Meaning |
|---|---|---|
| `--data-dir <dir>` | (required) | Keeps the TLS identity and the pairings; created if missing |
| `--port <port>` | `47800` | The port to listen on; `0` picks a free one |
| `--name <name>` | `Mac Media Center` | The name Home Control shows for this Mac |
| `--pairing accept\|decline\|ignore` | `accept` | How the simulated user answers pairing prompts |
| `--prompt-timeout <seconds>` | `60` | How long an ignored prompt stays open before it times out |

It prints one JSON object per line: first `{"event":"listening",…}` with the port and the certificate fingerprint,
then one line per event (`promptShown`, `paired`, `connected`, `disconnected`, `key`, `openLink`, `unpaired`,
`error`). Links are printed without their query. It reads one JSON command per line from standard input and stops at
`quit` or the end of input:

```json
{"command":"state","currentApp":"youtube","power":"on","nowPlaying":{"title":"Big Buck Bunny","state":"playing","position":12.5,"duration":596}}
{"command":"unpair"}
{"command":"quit"}
```

`mmc-sim` listens on all network interfaces and accepts every pairing prompt by default, so any Home Control on your
network can pair with it while it runs.

## Check against Home Control

Home Control's Mac adapter was added in
[Home Control pull request #286](https://github.com/Yukuhu/home-control/pull/286) and ships in Home Control v0.22.0 and
later. Both scripts need a Home Control checkout at that version or newer.

- `scripts/check-fixtures.sh <home-control-checkout>` checks that the protocol fixtures in
  [`docs/protocol/v1/fixtures`](docs/protocol/v1/fixtures) and Home Control's copy are identical.
- `scripts/e2e-home-control.sh <home-control-checkout>` runs the real Home Control against `mmc-sim` on loopback, with
  Home Control's LAN discovery and other LAN device modules switched off. It pairs from Home Control's Setup, keeps the
  control connection up across several pings, sends a key and a link, reports state and unpairs, and checks each step
  on both sides. It prints `e2e ok` when every step passed. It needs bash 4.1 or later, Java 25, Swift, `python3` and
  `curl`. `MMC_SIM_ARGS` passes extra `mmc-sim` options, for example `--pairing decline`, to try a failure path.

## Legal

Mac Media Center is an independent project. It is not affiliated with, endorsed or sponsored by Apple, Netflix,
Amazon, DAZN, Google or YouTube, Disney, NVIDIA, Valve or the Jellyfin project. Product names and trademarks belong to
their owners and are used here only to describe compatibility. Mac is a trademark of Apple Inc.

Mac Media Center does not circumvent DRM, geo-restrictions or other access controls. It is designed to play services
through their official websites and apps, with the user's own accounts, subject to each service's terms of use. Before
any helper script (remote-control navigation added to a service's web page) is used with a service, that service's
terms are reviewed; scripts are used only where the terms do not forbid them, and never on Netflix, where nothing is
injected into the page ([design](docs/superpowers/specs/2026-12-06-mac-media-center-design.md) §11.2 and §11.3).
None of the service playback exists yet.

## About the documentation

The design, the plans and the research notes were written with the help of AI coding agents.

## Links

- [Home Control](https://github.com/Yukuhu/home-control)
- [Protocol v1](docs/protocol/v1/README.md)
- [Design](docs/superpowers/specs/2026-12-06-mac-media-center-design.md)
- [Security policy](SECURITY.md)
- [Contributing](CONTRIBUTING.md)

## License

MIT, see [LICENSE](LICENSE).
