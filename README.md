# panki

A flashcard app for the Mac with Anki's scheduling and none of its windows. Cards are
plain markdown with LaTeX, written in one text field in the main window, and saved as
markdown files in a folder you choose.

Native Swift and SwiftUI. macOS 14 or later. MIT licensed.

## Writing cards

Click **Cards** (or press ⌘N) to see your cards. At the top there are two boxes, Front and Back, and a small one for tags. Type the front,
press Tab, type the back, and press ⌘↩ to add the card. The cursor returns to the front for the next
one.

```
Front:  What is the quadratic formula, for $ax^2 + bx + c = 0$?
Back:   $$x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}$$
```

**Cloze deletions** use double braces in the front. Each one becomes its own card, and
the back is optional:

```
The {{mitochondria}} is the powerhouse of the {{cell}}.
```

Number them to hide several together, and add a hint after `::`:

```
{{c1::Paris}} is the capital of {{c2::France::country}}, on the {{c1::Seine}}.
```

Brackets, quotes and the `$` around LaTeX close themselves: typing `{{` gives `{{}}`
with the cursor inside, and typing `}}` moves past the end. `$` gives `$$` with the cursor
inside, and a second `$` makes `$$$$` for display math. Select some text and type `{` to
wrap it.

A preview appears under the boxes as you type. Click any card in the list to edit it in
place.

### Tags

Tags are saved the way Obsidian writes them: `#biology`, nested as
`#biology/immunology`. In the Tags box you type them without the `#`.

- Tags you have used before are listed as you type, with the part you typed in bold.
  Return or Tab takes the highlighted one; the arrow keys move through the list.
- Space or a comma keeps exactly what you typed, which is how to make a new tag.
- The last level is enough: typing `immunology` gives `#biology/immunology`, as long as
  only one tag ends that way.
- `:` works as the level separator too, so `biology:immunology` is saved as
  `#biology/immunology`.
- Backspace in the empty box removes the last tag.
- Searching the card list for `#biology` finds the cards with that tag.

In the file, tags are the last line, after a blank line. Only a line made of nothing but
tags counts, so a `#` elsewhere in a card is ordinary text.

**Tags from Obsidian.** If your cards live in an Obsidian vault, choose File → Use Tags
from Obsidian Vault… and pick the vault. panki then suggests the tags your notes already
use, from `#tags` in the text and `tags:` in front matter, and keeps up as the notes
change. It only reads the vault. (The app is sandboxed, so it can't look outside the
cards folder until you pick the vault yourself.)

### Formatting

| You type | You get |
| --- | --- |
| `**bold**`, `*italic*`, `` `code` `` | inline formatting |
| `# Heading`, `- item`, `1. item`, `> quote` | headings, lists, quotes |
| fenced code blocks and tables | code and tables |
| `$x^2$` or `\(x^2\)` | inline math |
| `$$…$$` or `\[…\]` | display math |
| paste an image | the image, saved in the folder's `media/` |

LaTeX is typeset natively with [SwiftMath](https://github.com/mgriebling/SwiftMath). It
covers math mode (fractions, roots, sums, matrices, `aligned`, `cases` and so on), not
full LaTeX documents or packages. Clozes work inside formulas
(`$e^{i\pi} + 1 = {{c1::0}}$`) and around them (`{{$\cos x$}}`), and LaTeX's own double
braces are left alone.

## Studying

panki opens ready to study. Then:

| Key | Action |
| --- | --- |
| Space | Show the answer; then Good |
| 1 2 3 4 | Again, Hard, Good, Easy |
| ⌘Z | Undo the last answer |
| E | Edit the card |
| Esc | See, edit and add cards |

Each button shows when the card would come back.

## Decks

You don't need any. One folder of cards is enough, and nothing in the window asks you
to pick a deck. If you want several, each sub-folder is a deck: File → New Deck…, then
File → Deck to choose which one to study and add to. "All Cards" is everything.

## Scheduling

panki uses FSRS-6, the algorithm in current Anki, with Anki's default parameters:

- New cards go through learning steps of 1 and 10 minutes; forgotten cards relearn for 10 minutes.
- After that FSRS picks the interval that keeps your chance of recall at the deck's
  desired retention (90% by default).
- The study day rolls over at 4am, intervals get a little fuzz, and once you answer one
  card from a note its siblings wait until tomorrow.

The implementation is tested against expected values from the reference implementation,
[py-fsrs](https://github.com/open-spaced-repetition/py-fsrs).

Daily limits (20 new, 200 reviews) and desired retention are set from the sliders
button next to Study on the Cards screen. FSRS parameters are not yet optimised from your own review
history.

## Coming from Anki

In Anki, choose File → Export → "Notes in Plain Text". In panki, choose File → Import…
The first field becomes the front and the second the back; cloze notes and MathJax carry
over. Scheduling history, media and `.apkg` files are not imported.

## Your data

panki works on a folder. Choose one the first time you open the app (File → Open Folder…
to switch), and everything is kept there as plain files:

```
MyCards/
  Spanish/                    a folder is a deck; folders nest
    20261229-201403.md        one note per file: front, a line with only ---, back, #tags
    deck.json                 only if the deck's settings differ from the defaults
  media/                      pasted images
  .panki/
    format                    format version
    reviews/
      mac-1a2b3c4d.jsonl      review history, one file per Mac
```

- **Notes are yours to edit.** Write, rename, move or delete the files in any editor, or
  in Finder; panki notices while it is open. Moving a file to another folder moves the
  card to that deck. YAML front matter at the top of a file is skipped, so the folder
  also works as an Obsidian vault.
- **A file is a card when it parses as one.** A `.md` file without a `---` line or a
  cloze is listed as "not a card yet" and never studied.
- **File names must be unique in the whole folder**, because a card's history is tied to
  its file name. Renaming a file without changing its contents keeps its history;
  renaming and editing it while panki is closed makes it a new card.
- **Scheduling never touches your notes.** Each answer appends one line of JSON to this
  Mac's log in `.panki/reviews/`. A card's schedule is its latest line across all logs;
  a card with no lines is new.
- **Syncing is whatever you already use.** Put the folder in iCloud Drive, Dropbox or a
  git repository. Each Mac writes only its own log, so two Macs never edit the same
  file; if both review the same card, the later answer wins.
- **Deleting moves files to the Trash.** History stays in the log, so putting a file
  back restores its schedule.

panki also keeps an index in its caches folder to stay fast. It is rebuilt from the
files whenever needed and holds nothing that isn't in your folder.

The app is sandboxed: it can reach only the folder you chose, and makes no network
requests except to load images you link by URL.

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
| `PankiCore/` | FSRS, scheduler, the folder vault and review log, markdown and cloze parsing, import; tests |
| `Panki/` | The SwiftUI app |
| `scripts/make-icon.swift` | Regenerates the app icon |

To run against a scratch folder instead of your own, pass `-vault <path>` with a path
inside the app's container.
