# Security policy

Mac Media Center is pre-alpha. Only the protocol core, the wss server and a Linux simulator exist, and they have
known hardening gaps. Do not run it in production or on a network you do not trust.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's private vulnerability reporting: open the repository's
**Security** tab and choose **Report a vulnerability**. Do not open a public issue for a vulnerability. If the
**Report a vulnerability** button is missing, open an issue that only asks for a private contact, without any details
of the vulnerability.

Include what you found, how to reproduce it, and what an attacker could do with it.

## Scope

- The Home Control ⇄ MMC protocol ([`docs/protocol/v1`](docs/protocol/v1/README.md)) and its implementation in
  `MMCProtocol`
- Pairing: the pairing prompt, client keys and the pairing store
- The TLS identity: the self-signed certificate and key the MMC creates and keeps, and the fingerprint Home Control pins
- The wss server in `MMCServer`, and `mmc-sim` as far as it exposes the server

Home Control's side of the protocol, its Mac adapter, belongs to the
[Home Control repository](https://github.com/Yukuhu/home-control); report problems in it there, also privately.

## Known issues

Hardening items that are already known and still open are listed in
[`docs/superpowers/plans/2026-12-07-plan-1b-carry-over.md`](docs/superpowers/plans/2026-12-07-plan-1b-carry-over.md).
Among them:

- `ControlHub`'s event stream is unbounded.
- Only a link's query is hidden: its userinfo and fragment still show in the protocol core's descriptions and mirrors
  of `openLink`, and in the simulator's output.
- One device with several source addresses can fill the connection caps (16 in total, 4 per address) and keep a
  reconnecting Home Control out for as long as it does so.
- On macOS the pairing store and the identity are flushed with `fsync`, which does not survive every power cut.

You do not need to report those again, but a report that shows one is worse than described is welcome.
