# panki

A flashcard app for the Mac with Anki's scheduling and none of its windows. Cards are
plain markdown with LaTeX, written in one text field in the main window.

Native Swift and SwiftUI. macOS 14 or later. MIT licensed.

## Writing cards

There is one field, at the top of every deck. Type a card and press ⌘↩.

**Front and back** are separated by a line containing only `---`:

```
What is the quadratic formula, for $ax^2 + bx + c = 0$?
---
$$x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}$$
```

**Cloze deletions** use double braces. Each one becomes its own card:

```
The {{mitochondria}} is the powerhouse of the {{cell}}.
```

Number them to hide several together, and add a hint after `::`:

```
{{c1::Paris}} is the capital of {{c2::France::country}}, on the {{c1::Seine}}.
```

A preview appears under the field as you type. Click any card in the list to edit it in
place.

### Formatting

| You type | You get |
| --- | --- |
| `**bold**`, `*italic*`, `` `code` `` | inline formatting |
| `# Heading`, `- item`, `1. item`, `> quote` | headings, lists, quotes |
| fenced code blocks and tables | code and tables |
| `$x^2$` or `\(x^2\)` | inline math |
| `$$…$$` or `\[…\]` | display math |
| paste an image | the image, stored with your collection |

LaTeX is typeset natively with [SwiftMath](https://github.com/mgriebling/SwiftMath). It
covers math mode (fractions, roots, sums, matrices, `aligned`, `cases` and so on), not
full LaTeX documents or packages. Clozes work inside formulas
(`$e^{i\pi} + 1 = {{c1::0}}$`) and around them (`{{$\cos x$}}`), and LaTeX's own double
braces are left alone.

## Studying

Press **Study**. Then:

| Key | Action |
| --- | --- |
| Space | Show the answer; then Good |
| 1 2 3 4 | Again, Hard, Good, Easy |
| ⌘Z | Undo the last answer |
| E | Edit the card |
| Esc | Back to the deck |

Each button shows when the card would come back.

## Scheduling

panki uses FSRS-6, the algorithm in current Anki, with Anki's default parameters:

- New cards go through learning steps of 1 and 10 minutes; forgotten cards relearn for 10 minutes.
- After that FSRS picks the interval that keeps your chance of recall at the deck's
  desired retention (90% by default).
- The study day rolls over at 4am, intervals get a little fuzz, and once you answer one
  card from a note its siblings wait until tomorrow.

The implementation is tested against expected values from the reference implementation,
[py-fsrs](https://github.com/open-spaced-repetition/py-fsrs).

Daily limits (20 new, 200 reviews) and desired retention are set per deck from the
sliders button next to Study. FSRS parameters are not yet optimised from your own review
history.

## Coming from Anki

In Anki, choose File → Export → "Notes in Plain Text". In panki, choose File → Import…
The first field becomes the front and the second the back; cloze notes and MathJax carry
over. Scheduling history, media and `.apkg` files are not imported.

## Your data

Everything lives in one SQLite file, with pasted images beside it:

```
~/Library/Containers/io.github.klahadore.panki/Data/Library/Application Support/panki/
```

The app is sandboxed and makes no network requests except to load images you link by URL.

## Building

Requires Xcode 26 or later.

```bash
open Panki.xcodeproj
```

Or from the command line:

```bash
xcodebuild -project Panki.xcodeproj -scheme Panki build
```

The logic lives in a separate package with no dependencies, `PankiCore`:

```bash
cd PankiCore && swift test
```

| Path | Contents |
| --- | --- |
| `PankiCore/` | FSRS, scheduler, SQLite store, markdown and cloze parsing, import; tests |
| `Panki/` | The SwiftUI app |
| `scripts/make-icon.swift` | Regenerates the app icon |

To run against a scratch collection instead of your own, pass `-collection <path>` with a
path inside the app's container.
