# UI v2: what changed

Design concept: **a parish register book.** Ruled margin with folio numbers, a brass ribbon on the current month,
entries with the date sitting in the margin. Whitewash paper, ink, wine (primary), brass (ribbon).
Fonts are self-hosted (Newsreader for headings and figures, Atkinson Hyperlegible Next for everything else; chosen for readability).
Icons are a small inline-SVG set (no Font Awesome, no CDN).

## Layout
- Phone: top bar (your name + parish), bottom tabs (Register / Reports / Settings), month list as a ruled register, round "+" button.
- Tablet/desktop (960px and above): left rail, two-page register spread, "New entry" button in the page header.
- Entries open in a bottom sheet (phone) or side panel (desktop). Tap a row to edit; Delete lives inside the edit form.
- Light by default. Dark is optional (Settings > Appearance) and never switches on its own.

## Bugs found and fixed in the previous build
- **Delete and Add Year never worked**: the dialogs read `form.returnValue` (does not exist), so they always resolved "cancelled". Rewritten in `js/utils.js`.
- Entry date defaulted to the UTC date (wrong day just after midnight in India); now local date, and limited to the month being edited.
- Settings overwrote `createdAt` on every save (removed).
- Desktop had no Sign out; Install button was permanently hidden. Both restored (Sign out in the rail and Settings; Install in Settings).
- Service worker precached deleted pages, so install could fail; it now tolerates missing files and caches the new shell, fonts and icons.
- Two overlapping "undefined name" paths are closed (profile is created and rendered through `js/profile.js`, with fallbacks).

## Removed
Legacy `entries.html` (had a reflected XSS), `entries.js`, `entryForm.js`, `entryService.js`, `pdf1.js`, `entries.css`, `modi.png`, the drawer/hamburger.

## Accessibility and contrast (WCAG)
All colours live only in `css/base.css`. Measured ratios:

| Pair | Light | Dark | Needed |
|---|---|---|---|
| ink on paper | 14.4:1 | 15.7:1 | 4.5:1 |
| ink on sheet | 15.9:1 | 14.5:1 | 4.5:1 |
| muted on paper | 5.7:1 | 8.1:1 | 4.5:1 |
| muted on sheet | 6.3:1 | 7.5:1 | 4.5:1 |
| muted on sheet-2 | 5.3:1 | 6.6:1 | 4.5:1 |
| wine text on sheet | 11.2:1 | 8.4:1 | 4.5:1 |
| wine text on paper | 10.1:1 | 9.1:1 | 4.5:1 |
| button text on wine | 11.6:1 | 8.9:1 | 4.5:1 |
| Celebrated chip | 6.7:1 | 7.5:1 | 4.5:1 |
| Pending chip | 5.9:1 | 7.7:1 | 4.5:1 |
| danger on sheet | 7.1:1 | 8.5:1 | 4.5:1 |
| Input border vs surface (UI, 3:1) | 3.5:1 | 3.7:1 | 3:1 |

Other: real `<button>`s, labelled icon buttons, `<dialog>`-style sheets with Esc to close and focus return, 44px+ tap targets,
16px inputs (no iOS zoom), `prefers-reduced-motion` respected, safe-area insets for notched phones.

## Tested (headless Chromium with a mocked Firebase)
Widths 320, 360, 390, 768, 1280, 1920: no horizontal overflow, nothing off-screen, all tap targets at least 44px, no console errors.
Flow: open month, edit, add, delete (with confirm), "+" button, Add Year then add entry (saved under the new year), reports sheet, settings, login, register, reset-password sheet, dark mode.
Screenshots are in `/screenshots`.

## Not tested (needs your real Firebase)
Real sign-in, real Firestore rules, push notifications, PDF download (jsPDF is blocked in my sandbox), and real-phone rendering.

## Your steps
1. `git add -A && git commit -m "ui v2"` then `firebase deploy --only firestore:rules,hosting`
2. Open DevTools > Application > Service Workers > Unregister once (or reinstall the PWA) so the old cached CSS is dropped.
3. Open `/.git/HEAD` on your live site. If it downloads, your repo was public; treat history as exposed.
4. Restrict the Firebase API key to your domains and enable App Check.
