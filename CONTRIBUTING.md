# Contributing

Thanks for your interest. Mac Media Center is pre-alpha; the
[design](docs/superpowers/specs/2026-12-06-mac-media-center-design.md) and the [protocol](docs/protocol/v1/README.md)
say where it is going.

## Commits

Use [Conventional Commits](https://www.conventionalcommits.org/): `feat:`, `fix:`, `perf:`, `docs:`, `test:`, `build:`,
`ci:`, `refactor:`, `chore:`, `revert:`, with an optional `(scope)` and a `!` for a breaking change. One logical change
per commit. CI checks every commit of a pull request, and releases are made from them: a `feat` or a `fix` on `main`
publishes a release ([CI and releases](docs/dev/ci-and-releases.md)).

## Before a pull request

Run `swift test` and make sure it passes. A change to the home screen (`Sources/MMCHome`, `Sources/MMCHomeServer` or
`mmc-sim`'s home screen options) should also pass its unit and browser tests, `npm test` in `Tests/HomeUI`; the
[README](README.md#build-and-test) says how to set them up. A change to `scripts/` or the workflow should pass
`node --test scripts/tests/*.test.mjs` and `shellcheck scripts/*.sh scripts/ci/*.sh`, and the summary's tests in
`scripts/pr-summary`.

## Protocol fixtures

The fixtures in [`docs/protocol/v1/fixtures`](docs/protocol/v1/fixtures) are shared byte for byte with Home Control,
which keeps a copy in `protocols/src/testFixtures/resources/fixtures/mac/v1/`. Change them in both repositories
together, and check that the copies match:

```sh
scripts/check-fixtures.sh <home-control-checkout>
```

A workflow also runs it every week against Home Control's `main`, and fails while Home Control has not taken a change
made here ([CI and releases](docs/dev/ci-and-releases.md#check-against-home-control)).

A change to the protocol or the fixtures should also pass the end-to-end run against the real Home Control:

```sh
scripts/e2e-home-control.sh <home-control-checkout>
```

Both need a Home Control checkout of v0.23.0 or later, which includes
[pull request #288](https://github.com/Yukuhu/home-control/pull/288) with the fixtures for the `inUse` and `failed`
refusals; v0.22.0, the first version with the Mac adapter
([pull request #286](https://github.com/Yukuhu/home-control/pull/286)), fails the fixture check. See the
[README](README.md) for what the end-to-end run needs.

## Keep secrets out

Never commit an MMC data directory or anything from one: `identity-key.pem`, `identity-cert.pem`, `pairings.json`, or
real client keys. The values in the fixtures are made-up examples; keep it that way.
