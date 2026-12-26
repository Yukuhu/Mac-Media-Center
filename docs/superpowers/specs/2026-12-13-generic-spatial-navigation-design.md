# Generic spatial navigation for websites outside the catalogue

**Status:** approved by the owner on 2026-12-13 as the short design below, and built in the same pull request, merged
on 2026-12-14 as pull request 45; "As built", at the end, says what was built and what the build decided. The owner
approved the details the design and the build marked as the designer's calls on 2026-12-14: they are marked
**[owner, 2026-12-14]**.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers refer to it), §11.2's layer 2, and the
[service surfaces design](2026-12-09-service-surfaces-design.md).
**Since 2026-12-21** a catalogue service gets the script too once its terms were read and allow it, by a record in the
registry; ARD and ZDF are the first ([ARD and ZDF](2026-12-21-ard-zdf-and-regions-design.md), owner). Where this document says
"only the `web` surface", "never a catalogue service's" or "the hosts every catalogue website claims", read that
exception with it: `skippedHosts(in:)` leaves such a service's hosts out, and `runs(in:)` is now `runs(in:registry:)`.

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
  once on a skipped host: the hosts every catalogue website claims, and their subdomains **[owner, 2026-12-14]**, plus a
  fixed list that holds whatever the catalogue holds: `netflix.com`, `disneyplus.com`, `primevideo.com`, `amazon.com`,
  `amazon.de`, `amazon.co.uk`, `dazn.com`, `youtube.com`, `youtu.be` **[owner, 2026-12-14]**.
- **What can take focus:** visible links, buttons, form fields, `summary`, elements with a `tabindex` or an interactive
  ARIA role, and pointer-style elements (computed `cursor: pointer`, the outermost one of a nested run). One that
  cannot take focus is given `tabindex="-1"` **[owner, 2026-12-14]**.
- **The arrows:**
  - With nothing focused, the first arrow focuses the visible candidate nearest the view's top left.
  - Then each arrow moves the focus to the nearest candidate that way, by geometry, and scrolls it into view.
  - With nothing that way, the key passes through: the page scrolls as before.
  - A key that moved the focus goes no further (`preventDefault` and `stopImmediatePropagation`); one that did not
    is left alone **[owner, 2026-12-14]**.
- **OK (Return):** on a link, button, form control or `summary`, Return passes through and the browser activates it as
  it does from a keyboard. On another candidate, the script calls `click()` while handling the trusted key. That click
  is not itself a trusted event, but it comes while the page has the user's activation, so full screen, sound and
  pop-ups it starts are allowed as after a user's click.
- **Text fields:** in a single-line field, ← and → move the caret and leave the field only at its start or end; ↑ and
  ↓ leave it. In a `textarea` or editable content, every arrow stays inside **[owner, 2026-12-14]**.
- **Full screen:** while the page is in full screen, every key passes through to the player.
- **The focus ring:** drawn by the script in an element of its own over the focused one, in a closed shadow root so
  that the page's styles cannot hide or restyle it: white, about 0.25rem thick, with a dark shadow so that it shows
  on any page, as the pointer's ring does. It follows scrolling and resizing, and hides while nothing is focused or
  the page is in full screen.
- **Known limit:** on a website the remote's rewind and fast-forward move the focus as ← and → do, unless the page is
  in full screen **[owner, 2026-12-14]**; mapping them apart waits for per-service adapters.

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
2. A page with a video: OK starts it; in full screen, ← and → seek. A player embedded from another site (YouTube's,
   Vimeo's) lies in a frame, which the arrows do not reach (frames are a non-goal): there only the pointer starts it
   **[owner, 2026-12-14]**.
3. A search field: the arrows reach it, the on-screen keyboard, opened as today, types into it, and ↓ leaves it.
4. A form with a `select`: ← and → choose its option, OK does not submit the form, and ↓ leaves it. With nothing below
   it, ↓ goes to WebKit, which opens the select's menu on the Mac: whether the remote's keys can work that menu is
   unknown, and if they cannot, the select's ↓ and ↑ should be kept from WebKit too **[owner, 2026-12-14]**.
5. A website with a link to Netflix: OK on it opens Netflix's page in the `web` surface with no focus ring, and ↓ does
   there what it does without the script. No test follows such a link: it may continue in a new web process (G21)
   **[owner, 2026-12-14]**.
6. Jellyfin signs in, browses and plays as before: every surface, Jellyfin's included, now answers WebKit's question
   about a response, as WebKit would without the method, and no macOS test reaches that method (G21)
   **[owner, 2026-12-14]**.

## Left to the builder

The scoring of candidates, how far beyond the view the scanner looks, the ring's exact look within the above, and the
names of files and functions.

## As built

Built by [the plan](../plans/2026-12-13-generic-spatial-navigation.md), in four steps, each with its tests. A review
then found pages where it failed; the fixes, each with its tests, are in the decisions below.

### Files

- `Sources/MMCHome/Resources/navigation/spatial.js`: the script, a classic script with no dependencies.
  - Its first statement sets `globalThis.mmcNavigationLoaded` to true, in the script's own world, which the page's
    world does not share: a test asks that world whether the script was loaded at all (G21).
  - Its pure core comes next: `skips` (whether a host is skipped), `pick` (which candidate an arrow takes) and
    `enter` (which one an arrow takes coming into the view from its edge). With the global `MMC_SPATIAL_CORE_ONLY`
    set to true, the script hands the core over as `mmcSpatialCore` and stops, so that Node can test it without a
    page.
  - The skipped hosts are written in as a JSON array, in place of `/* MMC_SKIPPED_HOSTS */ []`.
  - In a page it adds four listeners on `window`, `keydown` and `keyup` each while capturing and while bubbling, and
    nothing else until an arrow first moves the focus.
- `Package.swift`: the `navigation` folder is one of MMCHome's resources.
- `Sources/MMCHome/SpatialNavigation.swift`: `SpatialNavigation`, portable.
  - `world`: `mmc-navigation`, the content world's name.
  - `alwaysSkipped`: the fixed list, in the order above.
  - `skippedHosts(in:)`: the hosts of the registry's websites and the fixed list, lowercased, each once, sorted.
  - `script(skipping:)`: the resource with the hosts written in.
  - `runs(in:)`: true for the `web` surface only.
  - `skips(host:in:)`: the twin of the script's `skips`, by the same rule (G13).
  - `Script`: the built source and every host given; `runs(at:)` says whether the script runs on a page at a link.
  - `Hold`: whether the `web` surface's content controller holds the script, from the main frame's actions and
    responses the surface allows and the pages it commits (G21).
- `Sources/MMCMac/ServiceSurface.swift`: an init parameter, `navigation`, a `SpatialNavigation.Script`. When it is
  given, it runs as a `WKUserScript` at document start, in the main frame only, in the world
  `ServiceSurface.navigationWorld`, on the pages the surface loads it into (G21). The surface tells a
  `SpatialNavigation.Hold` of each main-frame action and response it allows, and of each commit.
- `Sources/MMCMac/MacApp.swift`: builds the `Script` once at start, from the bundled registry, and gives it to the
  surface `SpatialNavigation.runs(in:)` names: the `web` surface only.

### Tests

- **Node**, `Tests/HomeUI/unit/spatial.test.mjs` (25 tests): the core, loaded in a context with no page.
  - The mark is the script's first statement, and is set in core-only mode too.
  - Skipped hosts: subdomains, case, a trailing dot, empty names.
  - Picks: a grid, uneven layouts, cells that touch, boxes and lines that overlap a little, reach, a pick that does not
    depend on the candidates' order, the weight across the arrow, a page written right to left, controls laid over
    others (every stop reached from every other), and coming into the view from its edge.
  - The placeholder is there once.
- **Browser**, `Tests/HomeUI/browser/spatial.spec.mjs` (57 tests, no mmc-sim): fixture pages served through
  `page.route`, every other request refused, the script added with the fixed list written in, and real key presses.
  - On the skipped hosts Playwright loads the script all the same: the mark is set there, and the script's own check
    of the host stops it (the second guard, G13).
  - Beyond the list above: a focus scrolled out of sight, replaced or hidden by the page, a part of the page that
    scrolls by itself, nested pointer-style rows, editable text, what never counts as a candidate, containers that take
    focus, a page whose whole body is pointer-style, a focus trap, and a modal dialog.
  - And, from the review: the page's own widgets that take the arrows, key-ups, sticky headers and fixed bars, an open
    menu's panel, layers marked modal, a modal dialog in a shadow root, a candidate that refuses the focus, smooth
    scrolling, what a box clips away, links measured by what they show, a backdrop, open shadow roots, comboboxes,
    textareas, ranges, a page written right to left, OK on a dropdown that opens on mousedown, checkboxes, selects and
    players, the ring's closed root, its pixels and its redrawing, markup that shadows a document's properties, and
    the style reads of an arrow on a page of 20,000 elements.
  - CI runs it in its WebKit and Chromium jobs, in Playwright's builds of both engines on Linux. The machine it was
    built on could run Chromium only.
- **Swift on Linux**, `Tests/MMCHomeTests/SpatialNavigationTests.swift` (22 tests in two suites): the fixed list; the
  shipped registry's hosts and a made-up registry's; the hosts written in, and those left out; a script without its
  placeholder, or with it twice, refused; only `web` runs it.
  - `skips(host:in:)` with the Node tests' cases (`netflix.com.evil.test` not skipped, `WWW.NETFLIX.COM.` skipped,
    an empty host or entry skipping nothing).
  - `Script`: its source; that it runs on no catalogue website's own link and on no host of the fixed list; that a
    link with no host, as `about:blank`, keeps it; that a host left out of the script's own list for its characters
    is kept out all the same.
  - `Hold` (7 tests): a fragment of the website left while Netflix loads; a second try at a failed load, and a link
    from one of Netflix's pages to another, each with the script already out; redirects both ways; an earlier
    navigation's response; a page made from data, with no response.
- **Swift on CI's macOS job**, `Tests/MMCMacTests/ServiceSurfaceTests.swift` (3 tests, which compile and run only
  there), through the home window as the app sends the keys:
  - ↓ three times moves the focus over two links onto a pointer-style row. After the first ↓ there is one ring
    element, a child of `documentElement`, shown, lying on the focused link, with a shadow root the page cannot open.
    OK clicks the row once, and no link opens. The page's own listeners hear none of the keys the script used, nor
    their key-ups. A listener in the page's head that captures hears the arrows, which the script decides once the
    page has had them, but not Return, which it decides first: so the script was added before the page's own scripts
    ran. The page replaces its own `focus()`, and the script never calls it: in its own world it keeps WebKit's.
  - The same page at `https://www.netflix.com/`: the content controller does not hold the script, and the script's
    world has no mark. ↓ and its key-up reach the page's listeners unprevented, the focus stays on the body, there is
    no ring element, and the page's `focus()` is never called.
    - Then the page at `https://site.test/`: the controller holds the script, the mark is there, and ↓ moves the
      focus.
    - Then at `https://WWW.NETFLIX.COM./browse`, which WebKit keeps with its trailing dot: neither again, though a
      frame in that page loads from `127.0.0.1`, a host the script runs on.
    - Last, a load away from Netflix to a loopback socket that never answers is allowed. While it waits, the
      controller holds the script again, and the Netflix page is still shown, with no mark. Then the load is
      stopped, and the test checks only that the web view does not show Netflix's page with the mark: it does not
      say which page is shown.
    - Before, this step loaded `https://127.0.0.1:1/`. On CI's macOS job, once that load was started and stopped,
      the web view showed `about:blank`, with the mark (G21).
  - A website, then a load from a loopback socket that never answers, with the script built to skip `127.0.0.1` as
    well: the controller lets the script go. A fragment of the website, which WebKit asks about for the main frame
    (the test waits until the surface has counted it), leaves the script out, and the website keeps its own.

### What the design left to the builder

- **The scoring of candidates:** G1 and G2 below.
- **How far beyond the view the scanner looks:** G3.
- **The ring's exact look:** G12.
- **Names:** the files above. The ring's element is `div[data-mmc-focus-ring]`.

### Decisions made in the build [owner, 2026-12-14]

Where one changes a line the owner approved above, it says so.

- **G1, scoring.**
  - A candidate counts only if it lies wholly beyond the focused one's edge that way, with 1 px allowed for rounding, or
    if it comes after the focused one and overlaps it a little: links in a tight list, whose padding or font is taller
    than their line, or the tile next to one that grows on focus.
    - A little is up to a quarter of the shorter one's length along the arrow. Where links overlap by more, every second
      one is still skipped.
    - The two must also be in line across the arrow, by more than a quarter of the narrower one, and for ← and → by more
      than half. Otherwise, where two lines of links overlap, → would leave its line for a link on the line below.
  - Its score is the gap along the arrow plus twice the gap across it. For one that overlaps the focused one, the
    overlap's length counts in place of the gap along the arrow: so an open menu's next entry, which starts where the
    focused one ends, comes before a card that lies half under the menu.
  - One in line with the focused one (their spans across the arrow overlap by more than 1 px) comes first. For ← and
    → it always wins, so that the arrows keep to a row. For ↑ and ↓ it wins unless one to the side lies wholly nearer
    and scores lower, so that the next row is not skipped for being a little to the side.
  - With none in line, the lowest score wins. Among equals, the page's order decides.
  - A candidate laid wholly over the focused one (a wishlist button on a product card, a carousel's arrows on a
    slide), or one the focused one is laid over, counts for the arrow its middle lies towards from the focused one's
    middle, and comes before anything beyond. So the card's → reaches the button in its top right corner, and the
    button's ← or ↓ comes back to the card. One laid at the very middle is not reached this way.
- **G2, the first arrow.** Of the candidates on screen, the one whose top left corner is nearest the view's, in a
  straight line. On a page written right to left, its top right corner, changing "nearest the view's top left" for
  such pages.
- **G3, reach.** With something focused, an arrow looks no further than one view's length beyond the view.
  - It also leaves out candidates wholly behind the view (the user scrolled past them), and those wholly beside it
    across the arrow: ↓ does not reach an item of a row the user can scroll, lying off to the right, but → does
    (one a box clips away is no stop at all, G7).
  - With nothing within reach, the key goes to the page, so a long text with no link in it still scrolls.
- **G4, where an arrow starts.** From the candidate that is, or holds, the focused element, if it is on screen.
  - When the element the arrows focused leaves the page (a filter bar the page rebuilt, a button hidden with
    `display: none`), the focus falls to the body: the next arrow starts from where that element was last drawn, if that
    is on screen. Not where the page hid what is around the element with it (a cookie banner, the list a film's page
    takes the place of): what shows there now may start far above, so the arrow comes into the view from its edge, as
    from a focus off screen.
  - When that element keeps the focus but goes out of sight (a player's controls that fade out, or slide out of the
    player or the window; a button that turns transparent once pressed), the next arrow is left to the page, as if the
    script were not there: a player brings its controls back, and with nothing to take ↓ the page scrolls. The arrow
    after it goes on from the element, or, if that is still out of sight, from where it was last drawn. No arrow waits
    for it again before it has been back in sight. One that faded out in a bar over the page (a cookie bar, a "back to
    top" button) lay at no place in the page: from there the arrow comes into the view from its edge. A fixed or sticky
    part that covers half of the view or more is no bar: an app may keep its whole page in one.
  - When nothing lies that way from where an element that is hidden now was last drawn, the arrow starts afresh, as with
    nothing focused: a button may hide itself and open a layer whose buttons all lie above it. Not while the page can
    still be scrolled that way, to a text the button opened: the key goes to the page then. That does not count in a
    part of the page that stays put, or under one, nor where a whole view (half of the window or more) faded out with
    the button and another shows in its place.
  - A focus off screen, or one that left the page from somewhere now off screen, comes into the view from the side the
    arrow moves away from: ↓ takes the first candidate at or below the view's top edge, past what is fixed or sticky
    there (a header), unless nothing else lies that way. So ↓ after reading down a long page no longer jumps up to the
    header's logo.
  - Any other focus on something that is not a candidate (a `main` or a heading that a single-page app focuses) starts
    afresh, as with nothing focused.
- **G5, a `tabindex`, changing "elements with a `tabindex`".** Only a tabindex of 0 or more makes a candidate. A
  negative one lets the page's scripts focus an element, not the user, and would hold the focus. Neither `html` nor
  `body` is ever a candidate.
- **G6, nesting, changing "What can take focus" for what lies inside another stop.**
  - A control (a link, a button, a form field, `summary`, editable text, an element with an interactive ARIA role) or
    a pointer-style element that fits in the view is one stop. Nothing inside it is a candidate, so a button inside a
    clickable card cannot be reached on its own: the arrows stop on the card.
  - Any other candidate that holds candidates (a region with a tabindex, a pointer-style wrapper larger than the view)
    gives way to them. So does a pointer-style element as large as the view: the backdrop behind a dialog, which
    closes it when clicked.
  - Only the outermost of a pointer-style run counts. Under a pointer-style body, or in a pointer-style list taller
    than the view, every element is pointer-style, so a card the page made clickable cannot be told from the rest:
    only links and other controls are stops there.
- **G7, visible, beyond the rules above.**
  - At least 2 px each way, and `pointer-events` not `none`.
  - Not transparent, nor inside something transparent or a closed `details` (`checkVisibility`, where the engine has
    it). So a real input laid transparently over a custom control is left out, unless its label is pointer-style.
  - Not cut off by a box it lies in. The walk carries the part of the view where what it visits could be seen, now or
    by scrolling:
    - `overflow: hidden` or `clip` cuts it to the box, along that way: a closed accordion's panel, a carousel's other
      slides. A box cut to nothing is not entered at all.
    - `auto` or `scroll` lets the user scroll it into the box, but not to before the box's start. A box of either kind
      that lies wholly where no one can see it, such as a fixed drawer that scrolls, parked off the view, is not
      entered.
    - A fixed part shows only what is on screen. Something placed absolutely is cut only by the box it is placed in.
    - The page itself cannot be scrolled to before its start, nor sideways while its overflow is hidden that way.
  - This changes "A menu parked off the page by `position: absolute` or a transform stays reachable": one parked before
    the page's start, or past an edge the page cannot be scrolled to, is no stop; one the page can be scrolled to is.
  - Not covered: something else, neither in it nor around it nor its label, lies on its middle and on four points
    around it, such as a sticky header, a cookie bar, or an open menu's panel. This is looked at for the pick only, and
    the next is picked. After 20 such picks, everything on screen that is covered is dropped at once: under a layer over
    the whole page that the page does not mark as modal (a consent wall, G8), the arrows reach the layer's buttons
    however many links it covers.
    - Not where one of the 20 lies past the edge of a box that scrolls and holds the focus, which is in sight: a long
      menu's entries past its box's edge lie over the page, and count as covered too. The key goes to the browser then,
      which scrolls the box, and a later arrow goes on in it. With fewer than 20 of them on screen, the arrow passes
      over them.
  - One off the screen is looked at once it is scrolled into the view. If a layer then lies over it (a consent wall, or
    the backdrop behind its dialog, in an open shadow root too), no scrolling gets it out from under there. The focus
    and the scrolling are taken back, and that arrow looks no further than the screen: so the arrows stay on the layer.
    - A layer is anything about as large as the view: it leaves at most an eighth of it free at each edge, for a scroll
      bar or the page's header.
    - Anything smaller over it leaves it a stop: a card's own link laid over the whole card, or a side menu or a row's
      first column that stays put while the row slides under it.
- **G8, where it looks.** The walk goes into open shadow roots; what lies in a closed one is out of its reach. While a
  modal dialog is open, only what is in it counts, a dialog opened modal in a shadow root too (Material's
  `md-dialog`). While a layer the page marks with `aria-modal="true"` (a consent wall, a lightbox) holds a candidate on
  screen, only what is in the last such layer counts.
- **G9, keys, changing "A key that moved the focus goes no further".**
  - None while an input method composes text.
  - An arrow is decided once it has been through the page, as it comes back up to the window. If the page prevented
    it, or moved the focus itself, the page used it, and the script does nothing: a slideshow, tabs or a game that
    takes the arrows keeps them. So the page's own listeners hear an arrow before the script moves the focus; one
    added on the window after the script's still does not.
  - Return is decided first, before the page hears it, so that a click and the page's own Return do not both act.
  - The key-up of a key the script used is kept from the page at the same point, so that a page that acts on key-up
    does not act twice.
  - When the page does not let the focus go (a focus trap, an inert part), the page is left as it was: the tabindex
    the script gave goes, and a focus the page moved elsewhere comes back. The next candidate is then tried, three in
    all, before the key goes on to the page.
- **G10, OK, changing "OK (Return)" and "one that did not is left alone".**
  - The click lands where a user's would: at the middle of the element's part on screen, on whatever lies there inside
    it (the link that fills a clickable row), else on the element itself. An SVG element, which has no `click()`, gets
    a click event.
  - Before the click come the pointer's and the mouse's press and release, at the same point, as with a user's click:
    a dropdown that opens on `mousedown` (Select2, in WooCommerce's checkout) opens.
  - A checkbox or a radio button the arrows focused is ticked with a click, and its Return goes no further: Return
    alone does not tick it, and in a form it may submit the form.
  - A `select` the arrows focused keeps its Return, which on the Mac submits its form. ← and → choose the option
    before or after, past those that cannot be chosen, with the `input` and `change` events a user's choice fires; at
    the first or the last, they move the focus on. ↑ and ↓ leave it. A select of several lines gets no rule of its
    own: an arrow moves the focus when a candidate lies that way.
  - A `video` or `audio` with the browser's own controls is a candidate, and OK plays or pauses it.
  - Only the element the arrows focused is clicked. If the page or the pointer has moved the focus since, Return goes
    to the page.
  - A Return that became a click goes no further, so that a page that also takes Return on the element does not act
    twice. The design left alone every key that did not move the focus.
  - Editable text keeps its Return, for a new line. The design would have clicked it.
- **G11, text fields, changing "Text fields".**
  - The single-line fields are those of type text, search, url, tel, password, email and number.
  - With text selected, the arrows stay in the field, to end the selection.
  - An email or number field does not say where its caret is, so ← and → leave it only while it is empty.
  - A field whose suggestions are open keeps ↑ and ↓, for the page to move through them: it, or the combobox around
    it, says `aria-expanded="true"`, it names an active suggestion (`aria-activedescendant`), or it has a list of its
    own (`list`) and holds text. Closed, ↓ leaves it.
  - A `textarea` or editable text, changing "every arrow stays inside": ← and ↑ leave it from its start, → and ↓ from
    its end, and every arrow while it is empty. A page that focuses one as it loads (Google's search box) no longer
    keeps the arrows from the page. Return stays with it.
  - A range keeps ← and → until it is at its least or its most; ↑ and ↓ leave it.
  - Written right to left, ← and → swap: ← moves towards the field's end.
  - Radio and date fields get no rule of their own: an arrow moves the focus when a candidate lies that way.
- **G12, the ring.**
  - 4 px of white (0.25rem at the browser's own text size, whatever size the page sets) just outside the element's
    box, with rounded corners, a thin dark line on each side of the white, and a soft dark shadow.
  - Its styles are inline and `!important`, set through the CSS object model.
  - Its element, `div[data-mmc-focus-ring]` with `aria-hidden`, is appended to `document.documentElement` at the first
    move, and again if the page drops it.
  - Where the engine has popovers, it is one, shown again at each move so that it sits above modal dialogs. Elsewhere
    it has the highest z-index.
  - While it shows, it is drawn again at each frame, and its styles are written only when it moved: what it surrounds
    may move with no event to say so (a carousel that slides on by itself, a transform). While it is hidden, it waits
    for the focus or full screen to change.
  - It surrounds what the element shows (G20).
- **G13, skipped hosts.** A host with a trailing dot (`www.netflix.com.`) names the same host, and is skipped too.
  - The rule: in lower case, without trailing dots, the host is a listed one or ends with "." and a listed one. An
    empty host, as `about:blank` has, is not skipped; an empty entry skips nothing.
  - The script (`skips`) and the surface (`SpatialNavigation.skips(host:in:)`) each apply it, and their tests share
    the cases.
  - The `web` surface loads the script into no page on a skipped host (G21). Should it run on one all the same, it
    reads the host and stops before it listens to a key or touches the page: the second guard. By then it has been
    loaded into that page, and has set its mark there.
- **G14, the fixed list, changing the list in "Where".** The code gives a reason for it that the design does not: it
  holds the catalogue's services, and those the catalogue may hold one day. After the design's nine it holds
  `tv.apple.com` (Apple TV+, in the main design's catalogue), `youtube-nocookie.com` and `youtubekids.com` (YouTube's
  other players), and Amazon's other storefronts (`amazon.ae`, `.ca`, `.co.jp`, `.co.za`, `.com.au`, `.com.be`,
  `.com.br`, `.com.mx`, `.com.tr`, `.eg`, `.es`, `.fr`, `.ie`, `.in`, `.it`, `.nl`, `.pl`, `.sa`, `.se`, `.sg`), as
  Prime Video plays on Amazon's own sites too. Today it adds Disney+, Amazon's sites, Apple TV+'s and YouTube's other
  players to the registry's hosts.
- **G15, the hosts written in.**
  - Only names of a-z, 0-9, dots and dashes, not empty, are written in, so that nothing can end the script's string.
    Others are left out.
  - Every host of the shipped registry passes, and a test checks it: a future website with a host outside those
    characters would fail that test.
  - The list is sorted, not in the order above.
- **G16, building it.** The app builds the script once at start, from the bundled registry.
  - If the resource is missing, or does not hold its placeholder exactly once, the app logs "the navigation script for
    websites could not be built: websites get the native keys only", and no surface gets the script.
  - So it fails closed: a script with its empty list would run on every host, Netflix's included.
- **G17, the surface.** `ServiceSurface` takes the script as an argument (`SpatialNavigation.Script`, with the hosts
  it skips) and does not look at its own id: `MacApp` decides, with `runs(in:)`. So a test can make a `web` surface
  with the script or without it.
- **G18, scrolling.** The focused element is scrolled into view at once, even where the page asks for smooth scrolling,
  so that a second arrow during the scroll finds it on screen. An engine that does not know `instant` scrolls as the
  page asks. If the element then lies under a fixed or sticky part of the page, it is scrolled to the view's middle.
- **G19, the page's markup.** A page's elements can take a document's property by name (`<img name="createElement">`),
  and a form's (`<select name="children">`), in every world. So the script reads the document's properties, and those
  its walk reads on elements, from the prototypes as they were when it started. If drawing the ring fails all the
  same, the key that moved the focus still goes no further.
- **G20, a link's rect.** What a user sees of it:
  - for a link that wraps onto a second line, its first line, not a box round both;
  - for an inline element, or one with next to no size (a block link holding only a float), the box round what it
    shows inside it too, such as an image. Not for one further than any arrow reaches.
- **G21, the surface keeps the script out of a skipped host's page, changing "at every load" in "Where".** This is
  how the owner's ruling below is built **[owner, 2026-12-13]**.
  - The `web` surface keeps its other scripts and the navigation script apart. Whether its content controller holds
    the navigation script is `SpatialNavigation.Hold`'s answer, from what WebKit tells the surface of the main
    frame's navigations. The surface changes the controller before it answers a question.
    - An action it allows (`webView(_:decidePolicyFor:)`, the navigation action) to a skipped host (G13) takes the
      script away, and marks a skipped page as on its way. An action to another host adds the script, unless a
      skipped page is on its way. Every action to a skipped host marks one, even with the script already out.
    - A response it allows (`webView(_:decidePolicyFor:)`, the navigation response) belongs to the navigation that
      makes the next page. The controller follows its host, whatever came before, and the mark says whether that
      host is skipped.
    - A commit (`webView(_:didCommit:)`) clears the mark: a page is made.
  - So it fails closed. An action does not say whether it makes a page. A fragment of the page shown makes none, and
    WebKit asks about it too, for the main frame (`FrameLoader::loadURL` in WebKit's source). A redirect comes from
    a load already under way. Before this rule, a fragment of the website left, made while a link's Netflix page
    loaded, put the script back before that page was made.
  - What failing closed costs: a website's page made with no response of its own, while a skipped page is on its way,
    has no script. Every page from the network has a response; the app gives no page as data.
  - When the answer changes, the surface removes every script and adds back the others, in their order, with the
    navigation script or without it.
  - The response's answer is WebKit's own for a delegate that does not decide, for every surface, Jellyfin's
    included: allow what WebKit can show (`canShowMIMEType`), cancel the rest. That is what WebKit's
    `NavigationState` does without the method; Apple's page on `response` says that allowing a type WebKit cannot
    show makes the navigation fail.
  - A page already shown keeps what it was loaded with while the navigation away from it waits. The macOS test
    checks it, and CI's macOS job has passed it: while a load from a loopback socket that never answers waits, the
    controller holds the script and the Netflix page has no mark. Once that load is stopped, the test checks only
    that the web view does not show Netflix's page with the mark.
  - What the web view shows when that navigation never arrives depends on how it ends. On CI's macOS job, a load
    from the Netflix page to `https://127.0.0.1:1/` was started and then stopped. The web view then showed
    `about:blank`, not the Netflix page, and that empty page had the script and its mark. `about:blank` has no host,
    so it keeps the script by design (G13).
    - The cause, by WebKit's source: port 1 is on WebKit's list of blocked ports, and WebKit refuses a main-frame
      load to such a port at once. A WebKit older than a fix of June 2026 (315513@main) then commits an empty
      `about:blank` page in place of the page shown, and a script the controller holds runs in it at document
      start. By the source, the refusal commits that page by itself, so no stop is needed for it; in what order
      the refusal and the stop came on CI, the source does not tell. Newer WebKit fails such a load and commits
      nothing.
    - By the same source, as far as it was read, an ordinary failure (no answer, a refused connection, a bad
      certificate) or a stop of a waiting load commits no page, so the page shown stays.
    - All of this is read from WebKit's source, not from Apple's documentation, and was not run on macOS. CI's log
      does not name its WebKit build: its result matches the code before the fix, which is not a proof.
  - A surface without the navigation script, as the Jellyfin surface, is never touched.
  - A link that asks for a new window (`window.open`, `target="_blank"`) comes back as a load in the same web view
    (`webView(_:createWebViewWith:for:windowFeatures:)`), which is decided as any other main-frame navigation.
  - The script is for the main frame only, so a skipped host's page in a frame never gets it. A frame's own
    navigations do not change what the controller holds (the macOS test checks it).
  - The surface makes its `WKUserContentController` and assigns it to the configuration before it makes the web
    view, as Apple's page on the class says. Tests read what it holds from the surface, since `WKWebView`'s
    `configuration` is documented as a copy.
  - What Apple's documentation says, which this relies on:
    - [`webView(_:decidePolicyFor:decisionHandler:)`](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webview(_:decidepolicyfor:decisionhandler:)-2ni62):
      the web view calls it "after the interaction occurs but before it attempts to load any content".
    - [`webView(_:decidePolicyFor:decisionHandler:)` for a response](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webview(_:decidepolicyfor:decisionhandler:)-19mn2):
      it asks "after the response to the navigation request is known";
      [`isForMainFrame`](https://developer.apple.com/documentation/webkit/wknavigationresponse/isformainframe) says
      whether the response targets the main frame.
    - [`webView(_:didCommit:)`](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webview(_:didcommit:)):
      after the response is approved, the web view calls it "immediately before it starts to update the main frame".
    - [`WKUserScriptInjectionTime.atDocumentStart`](https://developer.apple.com/documentation/webkit/wkuserscriptinjectiontime/atdocumentstart):
      the script is injected "after the creation of the webpage's document element".
    - [`WKNavigationAction.targetFrame`](https://developer.apple.com/documentation/webkit/wknavigationaction/targetframe):
      nil when the target is a new window.
    - [`WKUserScript.init(source:injectionTime:forMainFrameOnly:in:)`](https://developer.apple.com/documentation/webkit/wkuserscript/init(source:injectiontime:formainframeonly:in:)):
      `forMainFrameOnly` true injects the script only into the main frame.
    - [`WKUserContentController`](https://developer.apple.com/documentation/webkit/wkusercontentcontroller): assign
      it to the configuration before creating the web view;
      [`removeAllUserScripts()`](https://developer.apple.com/documentation/webkit/wkusercontentcontroller/removealluserscripts())
      "removes all user scripts from the web view".
  - What it does not say: when a change to the content controller takes effect.
    [`addUserScript(_:)`](https://developer.apple.com/documentation/webkit/wkusercontentcontroller/adduserscript(_:))
    even calls its parameter the script to add "to the web view's current page". The macOS test checks it both ways,
    for a change made at an action: the change applies to the page the allowed navigation loads, and not to the page
    being left. CI's macOS job has shown both: no script and no mark at Netflix, both at a website, and no mark in
    the Netflix page while a load away from it waits, with the script in the controller. Each comes from a page
    given as data, and one run; a link a page follows is not exercised ("Not done").
    Nor does Apple say which navigations get an action or a response question. By WebKit's source, data it is given
    (`loadHTMLString`) is shown without a response question (`DocumentLoader::responseReceived`), and every page the
    macOS tests check comes from such data. So a change made at a response is never exercised on macOS.

### Limits for the owner to look at

- In a `textarea` or editable text, the arrows leave only from its start or its end (G11).
- A page that stops an arrow's propagation without preventing it keeps it from the script too: the focus does not
  move. A page that acts on an arrow without preventing it acts, and the script moves the focus as well (G9).
- Every arrow walks the whole page, reading each element's computed style once; a test counts the reads on a page of
  20,000 elements. In Chromium on the machine it was built on, an arrow took about 30 ms there, against the 120 ms
  between the remote's repeats. WebKit on a Mac has not been timed: CI's WebKit job notes its time in the report.
- Under a pointer-style body, and in a pointer-style list taller than the view, only links and other controls are
  stops: a card the page made clickable cannot be told from the rest (G6).
- A `select`'s menu, which WebKit opens on the Mac for ↓ or ↑ with nothing that way, or for Play/Pause (Space), may not
  answer the remote's keys (hand check 4).
- A field with a list of its own (`list`) keeps ↑ and ↓ while it holds text, whether its suggestions show or not.
- A player embedded from another site lies in a frame, out of the arrows' reach.
- A dialog or popover that the page opens after the last move shows above the ring until the next move.
- A button inside a clickable card is reachable only with the pointer (G6).
- **[owner, 2026-12-13]** A catalogue service's page that a link leads to in the `web` surface, Netflix's included:
  the README's promise stands, "Nothing will be injected into Netflix's pages, in any engine". So the `web` surface
  loads the navigation script into no page on a skipped host (G21). The script's own check of the host stays, as a
  second guard (G13). Said plainly:
  - The surface keeps the script out.
  - In the cases below, keeping it out rests on WebKit behaviour that Apple does not document.
  - Where that fails, the script is loaded into the page. It sets its mark and stops at once, before it listens to a
    key or changes the page. The promise is then broken, and the harm kept to that: the in-page check does not keep
    the promise a second way.

  These cases are left to that guard:
  - a page made with no response question. By WebKit's source, data it is given (`loadHTMLString`) is shown without
    one, and Apple does not list which loads get one. Such a page rests on its action alone: if another main-frame
    page is committed between that action and this page, a later action may add the script back first. The app gives
    no page as data; the macOS tests do;
  - a main-frame page WebKit makes without asking the delegate. Apple does not list the navigations it asks about, nor
    what a page restored from the back/forward cache does with user scripts;
  - a host that Foundation's `URL` reads differently from the page's `location.hostname`: the surface reads the one,
    the script the other;
  - the timing itself, should a change to the controller not reach the page the navigation loads, or reach the page
    being left (G21). An action that adds the script just after a skipped page commits, before WebKit makes that
    page's root element, is such a case;
  - a skipped page still shown while the controller holds the script. From an allowed navigation away from it until
    the next page is made, the controller holds what that next page gets. The macOS test's last step makes this
    state, and checks that the Netflix page has no mark while the load away from it waits. If that navigation never
    arrives (it fails, is stopped, becomes a download, or gets a response WebKit cannot show), the surface does not
    set the controller back, so the controller keeps the script until the next navigation. By WebKit's source, as
    far as it was read, an ordinary failure or stop commits no page, so the skipped page stays (G21). On CI's macOS
    job, a load to a port WebKit blocks, started and stopped, left `about:blank` instead, with the script: that is
    not the skipped page. Whatever page WebKit keeps showing, the in-page check stands behind a skipped one. If the
    skipped page makes a new document without a navigation (`document.open()` and a new root element) while the
    controller holds the script, WebKit may run the scripts at document start again: its source does so when a
    document element becomes available (`HTMLConstructionSite`). Apple does not say, and no test makes it.

  Now decided by the surface:
  - a fragment, or any other action that makes no page, while a skipped page is on its way: the hold fails closed
    (G21), and a macOS test checks it on CI.

  Now decided by the surface too, but untested on macOS, so the in-page check still stands behind them. Both rest on
  the response question and on a change made at a response reaching the page, which no macOS test reaches ("Not
  done"):
  - two main-frame navigations allowed before the first one's page is made, when the pages come from the network: the
    response question comes from the navigation that makes the page, and decides for it;
  - a server redirect. Only Apple's documentation is silent. WebKit's own source asks the navigation delegate about a
    server redirect, and picks the redirected page's process after that decision; the response question, which comes
    after every redirect, decides for the final page too. So the surface's choice should reach the redirected page.
    No test follows one.
- **[owner, 2026-12-14]** The risk left in the cases above is accepted under the D18 ruling. The ruling says that
  nothing is injected into Netflix's pages; in those cases the script may be loaded into one, and stops at once.

### What only CI's WebKit and macOS jobs check

- **WebKit** (the browser tests, in CI's WebKit job): that the page scrolls after a ↓ with nothing below; that the
  click from OK comes with the user's activation; popovers and `:modal`; `scrollIntoView`'s `instant`; `PointerEvent`;
  where a caret and a selection lie after WebKit's own arrows; the time an arrow takes on a large page.
- **The macOS tests:**
  - that `focus()` moves the page's focus though CI's window is never key;
  - that the page's world and the script's have prototypes of their own, which the check on the page's own `focus()`
    relies on;
  - that the ring shows in WebKit, on the focused element, with a closed shadow root;
  - that the script is added before the page's own scripts run (Return, decided first, never reaches a listener in
    the page's head);
  - that a change to the content controller, made as a navigation's action is allowed, applies to the page that
    navigation loads, and not to the page being left: no script and no mark at Netflix, both at a website, and still
    no mark in Netflix's page while a load away from it waits (G21);
  - that once that load is stopped, the web view does not show Netflix's page with the mark. Which page it shows,
    the test does not check: on CI, a load to a port WebKit blocks left `about:blank`, with the script (G21);
  - that a frame's navigation leaves the controller alone, and that a fragment of the website left, while a skipped
    page loads, does not put the script back (G21).
- They record, but do not check, whether OK's click came with the user's activation. The browser tests check it,
  where the engine has `navigator.userActivation`.
- `MacApp`'s own wiring runs in no test: the macOS tests make their surfaces as it does, with `runs(in:)`, whose own
  tests run on Linux.

### Not done

- No test shows that the script stays out of frames (`forMainFrameOnly`): Playwright adds its scripts to every frame,
  and a macOS test would need a key sent into a frame of a window that is never key.
- No test follows a server redirect to a skipped host: a test cannot serve `https://www.netflix.com/`, and an app may
  not handle `https` itself
  ([`setURLSchemeHandler(_:forURLScheme:)`](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/seturlschemehandler(_:forurlscheme:))).
  Only Apple's documentation is silent on redirects: WebKit's own source asks the delegate about one, and about the
  response after it (the limits above). The in-page check is a second guard there too (G13).
- No macOS test reaches the response question. By WebKit's source, data given with `loadHTMLString` is shown without
  one, and each page the tests check comes from such data; the other loads never answer, or go to port 1, which
  WebKit refuses before it connects. The Linux tests cover the hold's rule for responses.
- The macOS tests reach each page with `loadHTMLString` and a base URL. A link the page follows to a skipped host,
  which WebKit may continue in a new web process, is not exercised, because a test cannot serve `https`.
- The controller is not set back to the shown page's host when a navigation away from it fails or is stopped. A
  navigation that a later one replaced can report its failure after the later one's action, and telling the two
  apart needs more than the hold keeps. The state this leaves is in the limits above.
- No macOS test makes a load away from a skipped page fail at the network, nor checks which page the web view shows
  after the last step's stop. By WebKit's source, as far as it was read, the skipped page stays in both cases, but
  nothing has run it (G21).
- Arrows held down are not thinned out when a walk takes longer than the remote's repeats: at the time measured, it
  does not.
