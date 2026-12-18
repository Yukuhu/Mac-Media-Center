# Typing into a service with the on-screen keyboard (Phase 1)

**Status:** built, and merged on 2026-12-09 as pull request 10. Its open questions for the owner are still open.
Builds on the [design](2026-12-06-mac-media-center-design.md) (§ numbers below refer to it), on
[Settings and the keyboard](2026-12-09-settings-and-keyboard-design.md) (the keyboard itself), on
[the input router](2026-12-09-input-router-design.md), [the service surfaces](2026-12-09-service-surfaces-design.md) and
[pointer mode](2026-12-09-pointer-mode-design.md).
Points only the owner can settle are listed at the end, under "Open questions for the owner"; everything else marked
**[designer's call]** may still be changed.

## Why now

Signing in to YouTube, Prime Video or DAZN needs typing (§11.1: "typed (on-screen keyboard)"). The on-screen keyboard
exists in the overlay, and its keys reach the host, but nothing opens it over a service, and the Mac app types
nothing. With a keyboard attached to the Mac that is fine for setup (§17), but not afterwards with only the remote
(D17).

## Goals

- Over a service, a long press of MENU on Home Control opens the on-screen keyboard.
- Each key typed on it reaches the field focused in the service as the key a keyboard attached to the Mac would send:
  letters, digits, symbols, umlauts, `.com`, Delete and Enter.
- The keyboard closes as before: Done, Back, Enter (after sending it) or Home.
- No script in the service (D18, §11.3): only native key events, so it works on Netflix too, later.

## Scope

**In:**
- `keyboard` in the router's vocabulary (§9.4), and a long press of MENU as its key.
- `HomeHost` opens the keyboard over a surface; a new surface closes it.
- The native keys for each keyboard action, portable and tested on Linux.
- The Mac app types them into the surface in front.
- Tests, docs.

**Out:**
- **Opening the keyboard by itself on a focused text field.** It needs a helper script (§9.4), which waits for the
  terms-of-use review (D18).
- **Knowing the field:** its label and whether it is a password. Without a script the MMC cannot read them.
- **Phone typing through Home Control** (§14.7), which comes later as the `text` command.

## The key [designer's call]

**A long press of MENU** (`MENU` with `startLong`) opens the keyboard while a surface is in front and the overlay has
nothing open. It answers the router design's open question about the `keyboard` key. A short MENU still does what it
did, which over a service is nothing yet. On the home screen a long press of MENU stays one MENU.

While the keyboard is open, the overlay has every key, as before; Back or Done closes it.

## The field it types into

The MMC cannot see the field, so **the keyboard opens as a secret one [designer's call]**: no label ("Type"), and it
echoes dots, never characters. On a TV in a living room a password shown in full is worse than a search echoed as
dots, and the field itself, in the page behind the keyboard, shows what it shows. Open question 1 asks about this.

Opening the keyboard leaves pointer mode as it is; the pointer waits behind the keyboard. A new surface coming to the
front closes the keyboard, as it ends pointer mode.

## The keys [designer's call]

Each action becomes native key events (key-down and key-up), as the remote's keys do (service surfaces design):

| Action | Keys |
|---|---|
| `insert` | one key per character: its own characters, and the US key code for a letter, digit, space or the symbols of the US layout; any other character (`ä`, `ß`, `€`, `§`) gets no key code, and the field still takes its text |
| `delete` | Delete (Backspace) |
| `enter` | Return |
| `close` | none |

Upper-case letters and shifted symbols carry Shift, so that a page reading the key sees what a keyboard would send.

## mmc-sim

No change in what it prints: the keyboard's keys print as before (`{"event":"keyboard","insert":"•"}` for a secret
field). The long press of MENU over a surface opens the keyboard on the overlay page.

## Tests

- **Swift, on Linux:**
  - the long press of MENU becomes `keyboard` only over a surface with the overlay closed;
  - `HomeHost` opens a secret keyboard with no label, a new surface closes it, and the keyboard's keys are reported
    as before;
  - the keys for each action: letters, upper case with Shift, digits, symbols, umlauts, `.com`, Delete, Enter, close.
- **Playwright, WebKit:** with a surface in front, the long press of MENU opens the keyboard on the overlay, with dots.
- **Swift, on CI's macOS job:** the keys for "aB@ä" reach a page's `keydown` with the right `key` and Shift. Whether
  the focused field also takes the text needs a key window, which CI's test process cannot have (pointer mode
  design), so that part is checked by hand.

## Checked by hand on a Mac

1. On YouTube's search, a long press of MENU on Home Control opens the keyboard; typing a search and Enter searches.
2. Signing in to Prime Video or DAZN with the keyboard: the e-mail address, `@` and `.com` included, and the password.
3. German characters (`ä`, `ß`) arrive in a field.

## Decisions made here [designer's call]

| # | Decision |
|---|---|
| K1 | A long press of MENU opens the keyboard, only over a surface |
| K2 | It opens as a secret keyboard with no label: the MMC cannot see the field |
| K3 | Each character is a native key event with the US key code where there is one, Shift for upper case and shifted symbols |
| K4 | A new surface closes the keyboard; pointer mode stays as it is behind it |

## Open questions for the owner

1. **Dots or characters.** The keyboard echoes dots, because it cannot tell a password from a search. Would you rather
   see the characters, and trust the room?
2. **The key.** A long press of MENU. Another key, or a key on the keyboard itself to switch the echo?
