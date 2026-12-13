# Generic spatial navigation for websites outside the catalogue

**Status:** approved by the owner on 2026-12-13 as the short design below; details marked **[designer's call]** are
for the owner to confirm in the pull request.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers refer to it), §11.2's layer 2, and the
[service surfaces design](2026-12-09-service-surfaces-design.md).

## Why

Goal 5, §11.1 and the README's Legal section promise that any website opened from a Home Control pinned link gets
"generic remote navigation". Today such a page, in the `web` surface, gets only native key events (↑ ↓ ← →, Return,
Space) and pointer mode. Most websites do nothing useful with arrows but scroll, so the remote cannot reach a link
without the pointer.

## Goals

- In the `web` surface, the arrows move a visible focus between the things on the page a user could click, by where
  they are on screen, and OK activates the focused one, as a user's click would.
- It works with Home Control's remote and with a keyboard-class local remote alike.
- It changes nothing anywhere else: no script on any catalogue service, and never on Netflix (D18, §11.3).

**Non-goals:** per-service adapters (layer 1, §11.2), which wait for D18's review; frames inside a page; typing (the
on-screen keyboard, already built, is unchanged); now-playing from websites.

**Anti-goals:** a page that worked with native keys stops working (a video in full screen that no longer seeks, a text
field the arrows cannot type in); a script that reaches a catalogue service's page because a link led there.

## Constraints

- **D18:** helper scripts only where a service's terms were reviewed and allow them, which none has been yet. The `web`
  surface may follow a link to any `https` page, a catalogue service's included, so the script itself must stay off
  every catalogue host, whichever surface it is in.
- **User gestures:** full screen, sound and pop-ups need a user's gesture. A script's `click()` is one only while a
  trusted user event is being handled; one the host calls from outside (`callAsyncJavaScript`) is not.
- **Shared keys:** the remote's rewind and fast-forward send ← and →, as left and right do (service surfaces design,
  V4).
- The page's own scripts must not reach or change the navigation script (a content world of its own, as Jellyfin's
  playback script has).

## Approaches

1. **A small scanner of our own, listening to the keys the page already gets (chosen).** It runs as a user script in
   its own content world and handles the trusted `keydown` events the surface already sends for the remote's keys, and
   that a keyboard-class remote sends itself. OK stays inside a trusted event, so it is a user's gesture.
2. **The host drives the scanner per command** (`callAsyncJavaScript` for each key): the host would decide every
   fallback, but OK would no longer be a user's gesture, and a keyboard-class remote's keys would bypass it.
3. **Adapt the WICG spatial navigation polyfill** (archived): it moves only between elements that already take focus,
   so it misses the clickable `div`s most sites are made of, and it is far more code to review than this needs.

## Design

- **Where:** only in the `web` surface, in the main frame, in a content world of its own, at every load. It stops at
  once on a skipped host: the hosts every catalogue website claims, and their subdomains **[designer's call]**, plus a
  fixed list that holds whatever the catalogue holds: `netflix.com`, `disneyplus.com`, `primevideo.com`, `amazon.com`,
  `amazon.de`, `amazon.co.uk`, `dazn.com`, `youtube.com`, `youtu.be` **[designer's call]**.
- **What can take focus:** visible links, buttons, form fields, `summary`, elements with a `tabindex` or an interactive
  ARIA role, and pointer-style elements (computed `cursor: pointer`, the outermost one of a nested run). One that
  cannot take focus is given `tabindex="-1"` **[designer's call]**.
- **The arrows:**
  - With nothing focused, the first arrow focuses the visible candidate nearest the view's top left.
  - Then each arrow moves the focus to the nearest candidate that way, by geometry, and scrolls it into view.
  - With nothing that way, the key passes through: the page scrolls as before.
  - A key that moved the focus goes no further (`preventDefault` and `stopImmediatePropagation`); one that did not
    is left alone **[designer's call]**.
- **OK (Return):** on a link, button, form control or `summary`, Return passes through and the browser activates it as
  it does from a keyboard. On another candidate, the script calls `click()` while handling the trusted key. That click
  is not itself a trusted event, but it comes while the page has the user's activation, so full screen, sound and
  pop-ups it starts are allowed as after a user's click.
- **Text fields:** in a single-line field, ← and → move the caret and leave the field only at its start or end; ↑ and
  ↓ leave it. In a `textarea` or editable content, every arrow stays inside **[designer's call]**.
- **Full screen:** while the page is in full screen, every key passes through to the player.
- **The focus ring:** drawn by the script in an element of its own over the focused one, in a closed shadow root so
  that the page's styles cannot hide or restyle it: white, about 0.25rem thick, with a dark shadow so that it shows
  on any page, as the pointer's ring does. It follows scrolling and resizing, and hides while nothing is focused or
  the page is in full screen.
- **Known limit:** on a website the remote's rewind and fast-forward move the focus as ← and → do, unless the page is
  in full screen **[designer's call]**; mapping them apart waits for per-service adapters.

## Tests

- **Node:** the geometry (which candidate an arrow picks), and the skipped hosts.
- **Playwright, WebKit and Chromium:** fixture pages with the script injected, driven by real key presses: the first
  arrow's focus, moving in a grid and across uneven layouts, scrolling to a candidate off screen, a key with nothing
  that way passing through, Return on a link and on a pointer-style `div` (a click that activates the page, where the
  engine has `navigator.userActivation`), text fields, full screen, the ring over the focused element, and no script
  on a skipped host (a fixture served at `https://www.netflix.com/` and a subdomain).
- **Swift, on Linux:** the script's resource, the skipped hosts written into it, and that only the `web` surface gets
  it.
- **Swift, on CI's macOS job:** through the home window, as the app sends them, the remote's ↓ and OK move the focus
  in a page in the `web` surface and activate it; the page's own scripts cannot see the navigation script.

## Checked by hand on a Mac

1. A news site and a shop from a Home Control pinned link: the arrows reach the menus and articles, OK opens them, Back
   goes back.
2. A page with a video: OK starts it; in full screen, ← and → seek.
3. A search field: the arrows reach it, the on-screen keyboard, opened as today, types into it, and ↓ leaves it.

## Left to the builder

The scoring of candidates, how far beyond the view the scanner looks, the ring's exact look within the above, and the
names of files and functions.
