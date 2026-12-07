# Mac Media Center

Mac Media Center (MMC) turns a Mac mini into a TV media center. It is controlled from Home Control over a small authenticated wss protocol, so a household can use the TV without a separate streaming box.

The design lives in `docs/superpowers/specs/`, and the wire protocol in `docs/protocol/v1/`.

## Testing

`swift test` runs the package's tests (source swiftly's `env.sh` first where Swift comes from swiftly).

Two scripts check this repository against a Home Control checkout that has the Mac adapter (its `feat/mac-adapter`
branch or later):

- `scripts/check-fixtures.sh <home-control-checkout>` compares `docs/protocol/v1/fixtures` with Home Control's copy
  and exits 1 with "fixtures differ" when they are not identical.
- `scripts/e2e-home-control.sh <home-control-checkout>` runs the real Home Control against `mmc-sim` on loopback. It
  checks the fixtures, builds Home Control's boot jar and `mmc-sim`, pairs from Home Control's Setup, sends a key and
  a link, reports state from the simulator and unpairs, checking each step on both sides, then prints `e2e ok`. On a
  failure it prints the last 50 lines of both processes' output and exits non-zero. It needs bash 4.1 or later, Java
  25, Swift, `python3` and `curl`; `MMC_SIM_ARGS` passes extra `mmc-sim` options (for example `--pairing decline`) to
  try a failure path. Each side's own tests only meet a fake of the other, so this run is what shows that TLS, framing
  and JSON agree between the two.
