# Research notes

The files in [`2026-12-06/`](2026-12-06) are the research behind the
[design](../superpowers/specs/2026-12-06-mac-media-center-design.md). They are AI-assisted notes from December 2026:
each topic was researched, then a verifier tried to disprove its findings. Several verifiers lost web search partway
through, so some verdicts rest on less checking than others (design §6).

| File | Topic |
|---|---|
| [`T1-service-playback.json`](2026-12-06/T1-service-playback.json) | Playback per service and engine |
| [`T2-tenfoot-web-navigation.json`](2026-12-06/T2-tenfoot-web-navigation.json) | Remote-only navigation, YouTube's TV interface, text entry |
| [`T3-macos-appliance-integration.json`](2026-12-06/T3-macos-appliance-integration.json) | macOS permissions, browser control, boot, power, HDMI, input, network |
| [`T4-jellyfin-on-mac.json`](2026-12-06/T4-jellyfin-on-mac.json) | Jellyfin clients, codecs, session protocol, Quick Connect |
| [`T5-home-control-adapter.json`](2026-12-06/T5-home-control-adapter.json) | How a Mac adapter fits into Home Control |
| [`T6-prior-art.json`](2026-12-06/T6-prior-art.json) | Steam, Kodi, Plex HTPC, Mac launchers, lessons |
| [`H-home-control-on-macos.json`](2026-12-06/H-home-control-on-macos.json) | Running Home Control on a Mac |

Each file has two parts:

- `research`: a summary, then findings, each with an id (such as `T1-F20`), a claim, details, sources and a
  confidence, followed by design implications and open questions (H ends with a recommendation instead);
- `verification`: the verifier's verdict on each finding it examined (`confirmed`, `corrected` or `uncertain`), with
  its reasoning, sources and any correction, and the findings the research missed (only T6 numbers them, as
  `T6-M1` and so on, at the start of each entry).

The design cites findings by id, for example T1-F20.

**They may be outdated.** Services, macOS and Home Control change; treat a finding as what was true, or believed, in
December 2026, and check its sources before relying on it.

Paths written `home-control/...` refer to the [Home Control repository](https://github.com/Yukuhu/home-control) at
commit `0ddaa8cd`.

Raw review transcripts and a code map of Home Control that were used while writing the design were not published.
