# Design

How Shinsoku looks, and the rules a new screen, dialog or control follows. The
tokens live in `app/lib/src/theme/` and the building blocks in
`app/lib/src/ui/widgets/`; use those rather than new values or one-off widgets.

## Principles

- **A tool, not a showcase.** Lists are dense and scannable; a screen shows facts,
  not decoration. The thing to do next is one button, not five.
- **Colour means something.** The accent gradient (violet → magenta → amber) marks
  Shinsoku and what moves: the logo, the one main button on a screen, progress that
  is running, the speed line. Everywhere else colour carries meaning only: **amber**
  for waiting or needing attention, **mint** for done or verified, **danger** for
  failed. All the rest is greys.
- **Flat, lit by hairlines.** Panels sit on the ground with a 1 px border. No glow,
  no gradient washes behind content. A shadow only under what floats (dialogs,
  menus, the phone's add button), and always black.
- **Words, not badges.** A state is a word in sentence case ("Waiting for a free
  slot"), with a dot when it sits in a pill. Labels are sentence case too; the only
  capitals left are the sidebar's section names (BY STATE, LIBRARY) and the strip's
  THROUGHPUT.
- **Readable.** Every text colour clears 4.5:1 on what it sits on. `low` is the
  dimmest text; `faint` is for tracks, dividers and disabled icons, never text.

## Tokens

Colours (`SColors`, dark; light and pure black follow the same roles):

| Token | Dark | Use |
| --- | --- | --- |
| `bg0` | `#141317` | The window's ground |
| `bg1` | `#1A191E` | Cards, panels, the phone's tab bar |
| `bg2` | `#201E25` | Hover; menus |
| `bg3` | `#28262E` | The current sidebar line or tab; pressed |
| `zebra` | `#17161A` | Every other row of a list |
| `selected` | `#221F2A` | The selected row |
| `input` | `#0F0E12` | Inside text fields and the search pill |
| `line` / `lineHi` | `#2C2A32` / `#3A3742` | Hairlines; outlined buttons |
| `hi` / `soft` / `mid` / `low` | `#F3F1F7` / `#C9C5D1` / `#9D99A6` / `#8A8493` | Text, strongest to dimmest |
| `faint` | `#48454F` | Tracks and dividers only |
| `amber` / `mint` / `danger` | `#FFC24D` / `#7FE0B0` / `#FF7A6B` | Waiting, done, failed |
| accent | `#A25CFF` → `#FF63B6` → `#FFCE4D` | See Principles; `accentWash` is its quiet tint |

Type (`SText`, through `context.colors.text`):

- **Body** in the system's own font: Segoe UI Variable (Segoe UI before Windows
  11), Roboto on Android, the desktop's sans on Linux. `uiSm` 12, `uiBase` 13.5,
  `uiMd` 14.5; `fieldLabel` over a field; `section` for the capitalised sidebar
  names.
- **Headings** in Space Grotesk (bundled): `head()`, `uiLg`, `uiXl`. Page titles,
  the selected download's name, card and dialog titles, the wordmark.
- **Figures** in JetBrains Mono (bundled): `mono*`. Sizes, speeds, times,
  percentages, hashes, paths.

Corners: **6** for small buttons, icon buttons and inputs; **8** for medium buttons,
list items, menus and segmented controls; **12** for cards, dialogs and panels; a
**pill** for search, chips and status pills.

Sizes: desktop table rows 56 px (68 when the bar moves under the name), phone rows
76, sidebar lines 34, the top bar 52, the status bar 30. Pages are padded 24 on
desktop and 16 on a phone. Touch targets on a phone are at least 44 px: the shared
controls see to it (`isTouch`, `touchPad`), and may be drawn smaller than they answer.
What holds text grows with it (`heightFor`, or a least height), as people read at up to
twice the size.

## Layout

**Desktop.** One top bar holds the logo, the search pill (Ctrl+F), Add URL and the
window buttons; its empty parts move the window. The search pill is also where
commands and pasted links go: what it offers drops down under it, the one Enter runs
marked with its key; a link in it never filters the list. Under it: the sidebar (the two
lists, By state, the Library, storage, Settings), the page, and for a selected
download a pane on the right. A status bar runs along the bottom: what is going on
at the left, and for the selected download what Enter does and **Actions Ctrl K**
at the right, each with its keys in caps. Short news ("Link copied") takes its left
end for a few seconds instead of a snack bar.

**Keys.** Every action on a download has one list (`downloadActions`): its main one
first (what Enter does), the rest in groups. Ctrl K shows that list over the right
end of the status bar, the ⋯ menu shows it after the main action, and on a phone a
long press shows it as a sheet. A new action goes in that list, with its keys, and
appears in all of them. Keys act only while nothing else takes them: never while a
text field has focus.

**A page** starts with `PageHeader`: the title and a count in the heading font, one
summary line under them ("4 running at 67.4 MB/s · 1 paused"), and its tools on the
right, sort first. When the page is too narrow for labelled buttons they fold into
icons and a ⋯ menu.

**Lists are tables**: sentence-case column names, every other row shaded, the
selected row marked with a 2 px accent line on its left. As the table narrows it
drops columns: speed and time left move under the name, then the progress bar does.
In Completed the average speed goes first, then the checksum moves under the name.
Rarely used actions go in the row's ⋯ menu, not in more buttons. Sorted by status,
a list gets a `SectionHead` over each state (its name and count, the shading
starting again under it); with one state in view there is none.

**Phone.** A header with the logo and search; the page header; chips for the states
there are; rows between hairlines; tabs along the bottom with a pill behind the
current icon; one add button. A download opens as a page of its own, using the same
single column as the desktop pane. Menus on a phone are sheets from the bottom
(`showActionSheet`), one line an action, with up to four tiles above for what's wanted
most; all of a menu shows without scrolling.

**The browser (Android).** Its tab trades the header for an address bar (the search
pill's shape), a 2 px accent line while a page loads, the page, and a bar of tools
along the bottom: back, forward, the page's media (in the accent when there is some to
take), the tabs with their count, and the menu. What the page asks about (save a
password, a pop-up blocked, hiding an element, a new link awaited) takes one panel
over the page's bottom edge, one thing at a time, its main button the primary one. It
goes when the page does; waiting for a new link lasts, as a line above the others. A
page that can't be opened has a page of ours in its place: what's wrong, and Try again.
Back undoes the last step: it leaves the address bar, then the page, then a tab a link
opened, and only then the browser.
Its settings are pages of their own built from the same cards and rows as Settings.
The gallery is black in either theme, as what it shows brings its own colours, with one
bar above (which one this is) and one below (its name, and Download).

**Messages** (snack bars) float over the page only: never over the sidebar, the status
bar, the tabs or the browser's bar. Their action is a small filled button in `hi`; the
accent isn't readable enough there in light mode. `say` shows them.

**Nothing is lost by accident.** What can be put back is done at once with **Undo** in
its message (closing every tab, removing a list or a script); what can't be asks first
(`askFirst`), as does leaving something typed and not saved. An action that shows
nothing of its own, such as copying, says it was done.

## Building blocks

| Widget | For |
| --- | --- |
| `SBtn` | Buttons: `primary` (the gradient, once per screen), `solid`, `ghost` (outlined), `plain`, `danger`; `sm` or `md` |
| `SIconBtn` | Icon buttons, always with a tooltip |
| `Pill`, `StatusLabel` | A small rounded label; a download's state with a dot |
| `stateWord`, `stateColor` | A download's state for a table cell |
| `PageHeader`, `ActivePageHeader` | The top of a page |
| `ThroughputStrip` | Total speed and its line |
| `SortButton`, `KindFilterButton`, `StateChips` | Ordering and narrowing a list |
| `NoMatches` | In place of a list a search or filter left empty |
| `EmptyNote` | In place of a list with nothing in it yet: what goes here, and how |
| `say`, `askFirst`, `DialogPanel` | A message, with or without Undo; a question; the panel a small dialog sits on |
| `showSMenu` | A menu under the control that opened it |
| `SSearchInput`, `SSegmented`, `SToggle`, `VoltSlider` | Inputs |
| `KeyCaps` | Keys in small outlined caps, after an action or a hint |
| `SettingsCard`, `SettingsRow` | A group of settings and one setting in it |
| `showActionSheet` | A phone's menu, as a sheet from the bottom |
| `SaveFolderRow` | Where a download goes, with Change and Use default |
| `SectionHead`, `linesOf` | A header over each state's rows, when sorted by status |
| `showActionPanel` | Ctrl K: one download's actions, narrowed as you type |
| `VoltBar`, `ExtChip`, `ShinsokuLogo` | Progress, a file's kind, the mark |

## Writing

Sentence case everywhere. Say what happened and what to do next ("The download link
expired", then "Get a new link"), not an error code. Menu items and buttons are
verbs. Numbers sit in the mono font with their units.

## Checking a screen

Before a change to the UI goes in, look at it at 1240×800 and at 900×600 with the
pane open, at phone width (360), and in light and dark: nothing overflows, nothing
is cut off, text reads. The gallery in `docs/screenshots/` comes from
`lib/main_screenshots.dart` (`tool/screenshots.ps1`) and is retaken when what it
shows changes.
