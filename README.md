# Mac Media Center

Mac Media Center (MMC) turns a Mac mini into a TV media center. It is controlled from Home Control over a small authenticated wss protocol, so a household can use the TV without a separate streaming box.

The design lives in `docs/superpowers/specs/`, and the wire protocol in `docs/protocol/v1/`.

## Testing

`swift test` runs the package's tests (source swiftly's `env.sh` first where Swift comes from swiftly).

Two scripts check this repository against a Home Control checkout that has the Mac adapter (its `feat/mac-adapter`
branch or later):

- `scripts/check-fixtures.sh <home-control-checkout>` compares `docs/protocol/v1/fixtures` with Home Control's copy
  and exits 1 with "fixtures differ" when they are not identical.
- `scripts/e2e-home-control.sh <home-control-checkout>` runs the real Home Control against `mmc-sim` on loopback, with
  Home Control's LAN discovery and its other LAN device modules switched off. It checks the fixtures and builds Home
  Control's boot jar and `mmc-sim`. It then pairs from Home Control's Setup and checks the pairing and the control
  connection on both sides, keeps that connection up across several of Home Control's liveness pings (checked on both
  sides), sends a key and a link from Home Control and checks that `mmc-sim` received them, and finally reports state
  from `mmc-sim` and unpairs there, checking both on Home Control's dashboard only. It prints `e2e ok` when every step
  passed. On a failure it prints the last 50 lines of both processes' output and exits non-zero. It needs bash 4.1 or
  later, Java 25, Swift, `python3` and `curl`; `MMC_SIM_ARGS` passes extra `mmc-sim` options (for example
  `--pairing decline`) to try a failure path. Each side's own tests only meet a fake of the other, so this run is what
  shows that TLS, framing and JSON agree between the two.
