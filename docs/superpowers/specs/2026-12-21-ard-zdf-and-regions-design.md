# ARD Mediathek and ZDF, tiles by region, and a recorded terms review

**Status:** built, and merged on 2026-12-21 as pull request 58, with the script on ZDF only. Its open question was
settled the same day: the owner read ARD's terms, and ARD gets the script too, in a second pull request.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers refer to it): §9.8, §11.1, §11.2, D11 and
D18. Also on [the service surfaces](2026-12-09-service-surfaces-design.md) and
[generic spatial navigation](2026-12-13-generic-spatial-navigation-design.md). Everything marked **[designer's call]**
may still be changed.

## Settled by the owner (2026-12-21)

- The next services are **ARD Mediathek and ZDF**. Disney+, Paramount+, WOW, Joyn and RTL+ are not part of this.
- A service shows on the Apps row **by the Mac's region**.
- **ZDF and ARD get the navigation script**, each with its terms review recorded in the registry: ZDF first, and ARD
  once its terms had been read and the owner had answered that they allow it.

## Goals

- On a Mac set to Germany, Austria or Switzerland, the Apps row has a tile for ARD Mediathek and one for ZDF. On any
  other Mac it is as before.
- OK on a tile, or a link from Home Control to one of the two sites, opens the site in a surface of its own. It keeps
  its cookies, so the consent banner is answered once.
- On both, the arrows move a visible focus and OK activates it, as on a website outside the catalogue.
- D18 holds, and the registry says why: no helper script runs on a catalogue service without a recorded review.

## The terms

| Service | Terms | Read | What they say about this |
|---|---|---|---|
| ZDF | [zdf.de/nutzungsbedingungen](https://www.zdf.de/nutzungsbedingungen) | 2026-12-21, by the builder | Private, non-commercial use. Changes to ZDF's player and framing of its videos are forbidden. Nothing about scripts, automated access or browsers. |
| ARD | [ardmediathek.de/ard/nutzungsbedingungen](https://www.ardmediathek.de/ard/nutzungsbedingungen/) | 2026-12-21, by the owner | They allow the navigation script: the owner's answer. The builder could not reach the page and has not read it. |

The navigation script marks links and buttons as focusable, moves the focus between them and draws a ring. It does not
change a service's player or its content, and the page is the service's own, at its own address, in no frame. Two
limits:

- On a page in full screen every key goes to the player, as on any website. Outside full screen, the script may focus
  the player and click it, which is what a user's click does.
- ZDF's terms forbid changing "information or data" without consent. This design reads that as its content, not the
  focus. It is a reading by the builder, accepted by the owner, not legal advice.

## The registry

Two new optional fields.

**`regions` [owner; the form is the designer's call]:** ISO 3166-1 codes of two capital letters. The tile shows only
when the Mac's region is one of them. Missing means everywhere; an empty list, a repeated code or any other text is
refused.

- The region hides the tile, nothing else. A link to the site still opens in the service's surface, wherever the Mac
  is: whoever sends the link wants the site.
- A Mac whose region is unknown, or not a country (`150`, Europe), shows no tile that lists regions.

**`terms` [designer's call]:** the record D18 asks for, for websites only.

```json
"terms": { "read": "2026-12-21", "source": "https://www.zdf.de/nutzungsbedingungen", "navigation": true }
```

- `read` is the day the terms were read, `source` the `https` page they were read on, `navigation` whether they allow
  the navigation script. All three are needed, so permission never stands without its review.
- `navigation: true` is refused for a website that claims a host of the fixed list (`SpatialNavigation.alwaysSkipped`),
  or one that overlaps it. So no entry can put the script on Netflix.

The two entries, after Netflix:

```json
{
  "id": "ard", "name": "ARD Mediathek", "icon": "antenna", "link": "https://www.ardmediathek.de/",
  "hosts": ["ardmediathek.de"], "regions": ["DE", "AT", "CH"],
  "terms": {
    "read": "2026-12-21", "source": "https://www.ardmediathek.de/ard/nutzungsbedingungen/", "navigation": true
  }
},
{
  "id": "zdf", "name": "ZDF", "icon": "antenna", "link": "https://www.zdf.de/", "hosts": ["zdf.de"],
  "regions": ["DE", "AT", "CH"],
  "terms": { "read": "2026-12-21", "source": "https://www.zdf.de/nutzungsbedingungen", "navigation": true }
}
```

- **Regions:** Germany, Austria and Switzerland [designer's call]. The broadcasters limit some titles to Germany; the
  sites say so themselves.
- **`antenna`** is a new glyph, a mast with waves, for both: no brand marks on tiles.
- Now playing reads the page's title, as for every service but Netflix.

## Where the script runs

One rule, in `SpatialNavigation`:

- **Surfaces:** `web`, and a service whose `terms` allow it.
- **Hosts:** everywhere but the hosts of the other catalogue websites and the fixed list. ARD's and ZDF's hosts are not
  skipped, so the script also runs on a page of theirs that another surface with the script is led to.
- The surface that gets the script keeps it out of a skipped host's page exactly as before (G21): a link from ZDF to
  Netflix opens in ZDF's surface, without the script.

## The region

- **The Mac app** reads the region of the Mac's settings (`Locale.current.region`) when it starts. A change shows after
  the next start.
- **mmc-sim** has no region unless `--region DE` gives one, so that its tiles do not depend on the machine it runs on.

## Tests

- **Swift, on Linux:** the shipped entries; tiles in and out of a region, and without one; a hidden tile's link still
  opening in its surface; each broken `regions` and `terms` refused by name; the hosts skipped and the surfaces that
  get the script, for terms unread, terms that forbid it and terms that allow it.
- **Browser:** with `--region DE`, both tiles on the row, reached and opened with the remote; without it, neither.
- **Swift, on CI's macOS job:** surfaces made as the app makes ARD's and ZDF's hold the script on their own pages and
  lose it on Netflix's; DAZN's, whose terms are unread, never holds it.

## Checked by hand on a Mac

1. Region Germany: both tiles show. Region United States, after a restart of the app: neither.
2. ZDF: answer the consent banner with the arrows and OK, open a programme, play it, full screen, Back. Leave the app
   and open it again: no banner.
3. ARD: the same.
4. Both play in the MMC's web view, live television too.
5. A link to each from Home Control opens in its surface.

## Out of scope

- Disney+, Paramount+, WOW, Joyn, RTL+ and Apple's TV app.
- A switch per tile in Settings.
- Home Control's side: it has no source that offers ARD or ZDF, and a pinned link needs nothing new.
