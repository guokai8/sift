# The look of the app

Sift is a tool, so the look is quiet. One accent colour, a small set of
sizes for text, and a spacing rhythm that every panel follows. The
panels are separated by hairlines and not by boxes, so that the window
reads as one surface rather than as a pile of cards.

Everything below lives in `app/Sources/Sift/Design.swift`. That file is
the only place a measurement or a colour is written down, so that the
whole app moves as one thing when one of them changes.

## The measurements

| Token | Value | What it is for |
|---|---|---|
| `hairline` | 1 | The line between two panels. |
| `barPadding` | 12 | The padding of the outside of a bar. |
| `barPaddingVertical` | 8 | The padding of the inside of a bar. |
| `barSpacing` | 10 | The spacing between the parts of a bar. |
| `corner` | 6 | The corner of a small control. |
| `pictureCorner` | 8 | The corner of a picture. |
| `sizeColumn` | 76 | The width of the column that holds a size. |
| `countColumn` | 44 | The width of the column that holds a count. |
| `nameInset` | 72 | The distance from the left of a row to the name of the file. |

The last three are what make the numbers line up. A row of the results
list has a check box and a picture before the name, and the heading of
the column has to sit above the name and not above the check box, so
the heading is pushed in by `nameInset`. The sizes are given a width of
their own and are lined up at the right of it, so that the eye can go
down the column and compare two numbers without reading either of them.

## The colours

The colours are the system's own, so that the app looks at home in the
light appearance and in the dark one, and follows the accent colour the
user has chosen.

| Token | What it is |
|---|---|
| `separator` | The system's separator colour, for the line between two panels. |
| `barBackground` | The system's control background, for the head of a panel. |
| `thumbnailPlaceholder` | The colour a picture stands for a file it cannot show. |
| `muted` | The system's secondary label, for text that is not the most important. |
| `faint` | The system's tertiary label, for the least important text. |

`faint` used to be `Color.secondary.opacity(0.7)`, which faded the text
past the contrast the guidelines ask for. The system's own tertiary
label is the step down from the secondary that is still readable.

## The type

| Token | Value | What it is for |
|---|---|---|
| `titleSize` | 13 | The title of a bar. |
| `bodySize` | 13 | The text of a bar and of a row. |
| `smallSize` | 11 | The lines that carry a fact the user looks for. |
| `sheetTitleSize` | 15 | The title of a sheet or a dialog. |
| `appTitleSize` | 34 | The title of the first-run screen. |
| `emptySymbolSize` | 30 | The symbol of an empty panel. |
| `warningSymbolSize` | 36 | The symbol of a warning. |

Every number the user reads as a number — a size, a count, a time — is
given `.monospacedDigit()`, so that the digits are the same width and
the numbers line up under each other.

The title of a bar and the line under it are one unit. The title says
what the panel is, the line under it says what is in it, and they are
held together in `PanelHeading` so that a panel always reads the same
way. The two are aligned on the top and not on the first baseline: a
title and a line under it are two lines, and the line under it hangs
below the baseline of the title, so aligned on the baseline it is cut
off.

## The parts

| Part | What it is for |
|---|---|
| `PanelHeading` | The title of a bar and the line under it. |
| `FilterBar` | A bar that holds the filter of a list. |
| `SearchField` | The field the user types into. |
| `StatValue` | A number and the label under it. |
| `ResultSummary` | The bar that says what the results are. |
| `FilePicture` | A picture of a file. |

## The rules the parts follow

**One accent.** The accent colour marks what is picked and what the app
is pointing at. Nothing else is coloured, so that the accent keeps its
meaning.

**Numbers in columns.** Every size is in a column of `sizeColumn`
width and every count in a column of `countColumn` width. A column of
numbers that are lined up can be compared; a column of numbers that
are not is read one row at a time.

**Two lines to a row.** A row of the results says what the group is
and where the copies are. Anything more belongs in the inspector, which
is where a person goes when they want the details of one group.

**Headings for the columns.** The results list has a heading row that
names the columns, so that the numbers on the right can be read down
the column.

**Hairlines, not boxes.** The panels are separated by a line of one
pixel and not by a border and a background of their own. The window
reads as one surface.

**The system does the drawing.** The pictures are made by the system's
own Quick Look, the tags are the system's own Finder tags, and the
colours are the system's own. An app that draws its own copies of the
system looks like a stranger on the desktop.

## What was checked

The look was checked against the guidelines of `ui-ux-pro-max`, which
puts accessibility first:

- The body text keeps the contrast the guidelines ask for. The muted
  and the faint text are the system's own secondary and tertiary
  labels, not a grey of the app's own.
- Every icon-only button has an accessibility label and a help text.
- Every row says what it is and what it holds, to the voice over.
- The colours are not the only sign that something is picked: a picked
  group has a filled check box and a tick in the sidebar.
- The animation is the system's own and follows the system's setting
  for reduced motion.

The rendering is checked by `ShowcaseTests`, which draws the panels
with data that looks like a real scan and writes the pictures out, so
that the look can be looked at rather than only argued about.
