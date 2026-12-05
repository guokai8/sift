# Sift

A macOS app that finds files with exactly the same content and moves the
unwanted copies to the Trash.

The app never deletes anything. Every file it moves goes to the Trash,
and every move is written to a log before it happens.

## What it does

* Scans the drives and folders you pick, in parallel.
* Finds files whose content is byte-for-byte identical, and nothing else.
  Files that merely have the same name or the same size are not
  reported.
* Groups the copies, and shows how much space they take.
* Lets you choose which copy to keep.
* Previews a file with the system's own Quick Look panel, with the space
  bar, the way Finder does it.
* Moves the rest to the Trash, but only on drives where you allowed it,
  and only after checking each file again.
* Finds the pictures that look the same, even when they are in different
  formats or have been resized.
* Finds the folders that hold nothing.
* Scans on a timer, on its own, without anyone having to open the app.
* Comes with a command-line tool that does the same work from a script.

## How it is put together

```
core/     the Rust core: the scan, the hashing, the safety rules, the log
app/      the Swift app: the window, the model, the bridge to the core
```

The two talk through one function: `ds_call`, which takes a JSON command
and answers with JSON. Everything else — the file list, the volume list,
the cleanup plan — is JSON in both directions. There is no second
interface to keep in step.

### The core

| Module | What it does |
|---|---|
| `volume` | Which volumes are mounted, and what their identity is. |
| `scanner` | The parallel walk that finds the files. |
| `metadata` | The identity of a file, and the metadata that makes two files with the same content non-equivalent. |
| `hashing` | The sampled hash, the whole-file hash, the byte-for-byte comparison. |
| `duplicate` | The pipeline that puts those together. |
| `scheduler` | How many reads may be in flight on each device. |
| `browser` | The folder panel's directory listings. |
| `safety` | The rules that decide what may be moved to the Trash. |
| `storage` | The results and the operation log. |
| `perceptual` | The perceptual hash of a picture, and the tree that finds near hashes. |
| `similar` | The groups of pictures that look the same. |
| `emptydirs` | The folders that hold nothing. |
| `schedule` | The background agent that scans on a timer. |
| `ffi` | The C ABI the app calls. |

### How a duplicate is found

The pipeline narrows the files down in stages, and each stage is cheaper
than the one after it:

1. **Size.** Files of different sizes cannot have the same content.
2. **Identity.** Files that are hard links of each other are one file
   with several names, not several copies.
3. **Sampled hash.** A hash of the first, the middle and the last
   64 KiB. Two files with different content almost always differ here.
4. **Full hash.** The hash of the whole file.
5. **Byte comparison.** The two files are read side by side and compared.
   This is the only stage that is exact, and it only runs on the handful
   of files that got that far.
6. **Metadata.** Two files with the same content but different resource
   forks are not interchangeable.

Only the last stages decide. The hash stages exist to avoid reading the
whole disk.

### The safety rules

The rules are in `core/src/safety.rs` and they are the point of the app.

* **A keeper is never moved.** Every group has one file that is kept.
  The user picks it, or the first member is used.
* **The keeper's drive has to be online and allowed.** A keeper that is
  on a disk that is not there is not a keeper, and nothing in that group
  is moved.
* **The permission is for the drive, not for the path.** The permission
  carries the drive's UUID, which is read from the filesystem by the
  core itself. A disk that is unmounted and a different disk mounted in
  its place share a mount point and a name; they do not share a UUID, and
  the permission does not survive that.
* **The file has to still be the file that was scanned.** Its inode, its
  size, its timestamps and its content are checked again right before the
  move.
* **The intent is written before the move.** The log holds the intention
  to move a file before the file is moved, so that a crash between the
  two leaves a trace.
* **Anything unclear is a refusal.** The engine fails closed.

### The operation log

The log is a SQLite database in the app's support directory. It holds
what was intended, what was done, and where the file went. A file that
was moved can be put back.

## Documentation

| Document | What is in it |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the two halves fit together, and what each module does. |
| [PERFORMANCE.md](PERFORMANCE.md) | How much is read, and how the reads are scheduled. |
| [SAFETY.md](SAFETY.md) | Every rule that stands between the user and a lost file. |
| [DESIGN.md](DESIGN.md) | The colours, the sizes and the parts every panel is made of. |

## Building

```sh
./build.sh          # debug
./build.sh release  # release
```

The core is compiled by Cargo into a static library, and the app links
against it. `build.sh` sets `MACOSX_DEPLOYMENT_TARGET=14.0` itself:
Cargo reads its configuration from the working directory, and it is
invoked with `--manifest-path`, so `core/.cargo/config.toml` is never
read.

## Testing

```sh
cd core && cargo test    # the core: 100 tests
./verify.sh              # the safety rules, end to end
cd app && swift test     # the app: 96 tests
```

`verify.sh` builds synthetic files in a temporary directory and checks
that the core groups them, that the safety rules refuse a cleanup without
permission, that they refuse it on an offline drive, that they let it
through on an allowed drive, and that the keeper is never among the
targets. The temporary directory is removed afterwards. Nothing outside
it is touched.

The app's tests include one that builds the real window off screen and
draws it into a bitmap, so that the layout is checked and not only the
logic. The picture is taken from the screen, because the lists of the
window are drawn by AppKit tables, and a table does not draw into a
picture of the view.

`ShowcaseTests` draws the panels with data that looks like a real scan
and writes the pictures out, so that the look of the app can be looked
at rather than only argued about. See [DESIGN.md](DESIGN.md).

## The window

Three panels: the drives and the folders on the left, the duplicate
groups in the middle, and the files of the group that is focused on the
right. The toolbar at the top says what is being scanned, and carries
the **Scan** button.

Every panel has a divider on its edge, and the divider is dragged to
make the panel wider or narrower. The panels have no upper bound on
their width, so any of them can be made as wide as the window allows,
and the widths are remembered when the app is opened again.

The folder browser is a panel of its own, and it can be opened from the
**Browse** button in the toolbar. It shows the disk as a folder tree,
and the folder it is showing can be scanned from the **Scan** button in
its own header: the browser is where the user looks at the disk, and so
it is where the user says what to scan.

### Choosing what to scan

The **Scan** button in the toolbar scans what is picked now. The arrow
next to it opens a menu with three items, so that another place can be
scanned without leaving the window:

| Control | What it does |
|---|---|
| **Scan Other Folders…** | Opens the folder chooser and scans the folders that are picked. The drives that were picked are let go of. |
| **Scan Other Drives…** | Opens the drive chooser and scans the drives that are ticked. The folders that were picked are let go of. |
| **Rescan** | Scans again what is picked now. |

The same three items are in the menu of the place the app is looking
at, in the middle of the toolbar, and in the **Scan** menu of the menu
bar. A folder that is dropped on the window is scanned on its own.
**Scan Other Folders…** is on Command O.

The app is also a **Finder service**. Right-click a folder in Finder,
and **Scan for Duplicates in Sift** scans that folder. The item is in
the **Services** submenu, and it is there once the app has been opened
at least once: macOS asks the app what it can do the first time it
starts.

The **Browse Folders** panel has a **Scan** button of its own. It
scans the folder the panel is showing, so that the disk the user is
looking at is the disk that is scanned. The drives that were picked
are let go of, the same way they are when a folder is scanned from the
menu.

The list of the groups reads as a table. A heading row names the
columns, and the numbers sit under their heading in a column of their
own width, so that two sizes can be compared without reading either of
them:

```
☐  ▢  Q3 Report.txt                       3×       28 KB     56 KB
          keeping Q3 Report.txt · Desktop
```

The count of the copies is in a column of its own, the size of a copy is
under **SIZE**, and the space that can be freed is under **FREEABLE**.

| Shortcut | What it does |
|---|---|
| Command R | Scan now |
| Command O | Scan other folders |
| Command . | Stop the scan |
| Command Shift A | Select every file that is not the keeper |
| Command Shift D | Select nothing |
| Command Option R | Show the picked files in Finder |
| Command Shift C | Copy the path of a picked file |
| Command Shift H | Show or hide the history panel |
| Command Z | Put the last move back |
| Command Shift Z | Move the last put-back file to the Trash again |
| Space | Open Quick Look on the picked files, or on the copies of the focused group |
| Command Return | Open the folder of the picked file in Finder |
| Command , | Open the settings |

A file that was put back can be moved to the Trash again with Command
Shift Z. The move is undone and redone in the order it was done, and a
new cleanup makes the redo stack empty again: a redo of a move that
belongs to an older cleanup would move a file that the user has since
seen in a newer list.

### Choosing what to move

The **Keep** menu in the toolbar picks the files to move by the rule
that chooses the copy that is kept:

| Rule | The copy that is kept |
|---|---|
| Shortest Path | The one with the fewest folders in its path |
| Longest Path | The one with the most folders in its path |
| Newest | The one that was changed last |
| Oldest | The one that was changed first |
| First Drive | The one on the first drive, when the copies are on several |
| Last Drive | The one on the last drive, when the copies are on several |

The rule is a default. A group whose keeper was chosen by hand keeps
that keeper: the rule never takes a choice away.

The **Select** menu picks and unpicks without a rule: every duplicate,
everything, the other way round, or nothing.

### Removing the older versions

**Actions → Remove Older Versions** keeps the newest copy of every
group and picks the older ones, in one go. It is the shortcut for the
files that have been copied around and edited several times: the draft,
the copy in the backup folder, and the final version all have the same
content, and only the newest one is wanted.

The action sets the keeper rule to **Newest** and then picks every copy
that is not the keeper. The files are not moved straight away: the
picking is shown, and the move to the Trash is confirmed as with every
other move.

The rule **Newest** can also be set in the settings, and then every
scan keeps the newest copy of every group.

### Showing one kind of file

The **All Kinds** menu, next to the search field, narrows the results
down to the files of one or more kinds:

| Kind | The files |
|---|---|
| Images | jpg, png, gif, heic, tiff, webp, raw, psd and the rest |
| Documents | pdf, doc, docx, rtf, txt, md, pages, csv, xls and the rest |
| Archives | zip, tar, gz, 7z, rar, dmg, pkg, iso and the rest |
| Audio | mp3, m4a, wav, flac, aiff, alac and the rest |
| Video | mp4, mov, avi, mkv, webm and the rest |
| Code | swift, rs, py, js, ts, c, cpp, go, java, json, yaml and the rest |

Several kinds are chosen at once, and the results are those of all of
them. The menu has an **Other Extensions** field as well, where one
particular extension can be typed, for the file type that is not in a
kind. The extensions are separated by commas, and a leading dot does
not matter.

The filter is made by the core, in SQL, so that a page holds the groups
that match and not the groups that happen to be on the page. The count
in the summary is the count of what matches. The bulk picking follows
the filter as well, so that a picking never takes a file of a kind
that was filtered out.

The kinds in the settings are a different thing: they say what the
scan reads. A kind that is turned off there is never read at all, and
the scan is quicker. The kinds in the menu are a filter on the results
that are there.

### Grouping by category

The list of the groups can be grouped by the kind of file the groups
are. The **Category** switch in the filter bar does it, and it is on
by default.

Each category gets a heading with the symbol of the category, its
name, how many groups are in it, and the two numbers of the rows below
it: the size of all the files in the category, and how much of it can
be freed. The numbers sit in the columns of the rows, so that the eye
can go down the column and compare two categories.

The categories are the same six kinds the **All Kinds** menu filters
by, plus **Other** for the files that are in no kind of their own. A
group is in the category of its first copy, which is the copy whose
name the group is named after.

The grouping is made in the app and not in the core. The core pages
the groups, and a page holds the groups of many kinds; the app only
adds the heading, and the page is read the same way in both ways of
looking at the list.

### The organize mode

The toolbar has a switch between two ways of looking at the results.

**Groups** shows the duplicate groups one by one. It is the way to look
at a handful of groups and to read the details of each copy.

**Organize** shows the duplicates in buckets, so that they can be
picked and cleared away in bulk. A bucket is a set of groups that
belong together, and the buckets are made five ways:

| Bucket by | The bucket is |
|---|---|
| Folder | The folder the copies are in |
| Name | The name of the file |
| Extension | The extension of the name |
| Category | The kind of file it is: images, documents, archives, audio, video, code |
| Size | The band of size it is in |

The buckets come first, and the groups of a bucket come when the
bucket is opened. The buckets are made of every group the scan found,
not only of the ones on the page of the list, so a group that is on the
second page of the list is still in a bucket that is on the first page.

Each bucket says how many groups it holds, how many files there are in
it, and how much space can be freed. A bucket is picked with one click:
every duplicate in it is picked except the copy that is kept. The
**Select All** button picks every duplicate of the scan at once, and it
is done by the core in one go, so that it costs one read of the result
set and not one read per bucket.

The keeper of every group is left out of every bulk picking. The copy
that is kept is the copy that stays, and the core refuses to move a
file that has to stay.

The context menu of a bucket opens it, picks it, unpicks it, and opens
the folder in Finder. A bucket is picked without being opened, so that
picking one bucket does not disturb the bucket that is open.

### The order of the results

The results can be put in order, and the order can be turned over.

**Actions → Sort** orders the groups. The biggest duplicate comes
first by default, and the order can be by the size of the file, by the
number of copies, by the space that can be freed, or by the name. The
**Smallest First** item turns the order over.

The organize mode has a **Sort** menu of its own, next to the way the
buckets are made. It orders the buckets by the space that can be
freed, by the number of files, by the number of groups, or by the
name.

The order is made by the core, so that the page holds the groups that
are in the right place and not the groups that happen to be on the
page. The order of a group holds from one page to the next.

### Tags

Files are tagged with the tags macOS itself uses, so that the tags show
up in Finder. The tag is written to the file's extended attribute
`com.apple.metadata:_kMDItemUserTags`, which is where the system keeps
it.

The tags of the picked files are set from the **Tag** menu in the
toolbar, or from the context menu of a copy or of a group. The tag of a
file is shown next to its name in the inspector and next to the name of
the group in the list, as a dot of the colour the system gives that tag.

A tag of your own is made with **New Tag…**. The name is yours, and the
tag is written to the files in the same way as the system's own, so it
shows up in Finder as well. The names are listed in the settings, where
they can be forgotten.

The tags are read when a file is shown and not before: a scan of a
whole drive finds far more files than the window ever shows, and each
file that is shown would cost a trip to the disk.

### The history

Every file that is moved to the Trash is written down before it is
moved, and the record is kept. The **History** panel in the toolbar
shows that record, so that the user can see what the app did and can
put a file back. The panel is opened with the **Show History** item in
the **Actions** menu, or with Command Shift H.

## The settings

The settings are the system's own window, opened with Command and the
comma. There are five tabs.

* **General** — the appearance (follows the system, or is light or
  dark), whether the inspector shows a thumbnail of every file, the
  smallest file that is reported, whether hidden files are reported, the
  kinds of file that are scanned, the way the files are matched, the
  rule that chooses the copy that is kept, and the tags of your own.
* **Cleanup** — whether to ask before moving files to the Trash, and
  the drives that cleanup is allowed on. A drive that is unmounted and
  replaced does not inherit the permission, because the permission is
  for the drive's own identity and not for its name.
* **Advanced** — the folders that no scan ever enters. Nothing in them
  is read at all. The order the groups are shown in, and the smallest
  number of copies a group must have to be shown.
* **Rules** — the rules file. See below.
* **Schedule** — the scans on a timer. See below.

The files that are too small, hidden, or of a kind that is not wanted
are never read at all: the core leaves them out while it walks.

### The way the files are matched

The **Matching** setting says how much of the disk is read to decide
that two files are the same.

| Way | What it does |
|---|---|
| Quick | Puts the files together by their name and their size. Nothing is read. |
| Sampled | Puts the files together by a hash of their first, middle and last 64 KiB. Reads a small part of the disk, and finds the copies that were renamed. |
| Precise | Confirms the files byte for byte. Reads everything, and only the files that got that far. |

The sampled way is the one the app starts with: it finds the copies
that were renamed, and it reads a small part of the disk. The quick
way is the one to use when the disk is read-only or slow, and the
precise way is the one to use when a group has to be certain.

## The rules file

A cleanup that is worth doing is worth doing again. The rules file is
where such a cleanup is written down.

The file is at `~/Library/Application Support/Sift/rules.json`. It is
JSON, so that it can be written by hand and read by anything else. The
app does not have it: the app works the way it always did when the file
is not there.

```json
{
  "keeper": "newest",
  "exclude": ["/Users/someone/Library"],
  "cleanup": {
    "paths": ["/Users/someone/Pictures", "/Users/someone/Downloads"],
    "keeper": "newest",
    "ignore": ["/Users/someone/Pictures/Originals"],
    "movesFiles": true
  }
}
```

* `keeper` — the copy that is kept: `newest`, `oldest`, `shortest_path`,
  `longest_path`, `first_volume` or `last_volume`.
* `exclude` — the folders that no scan ever enters.
* `cleanup.paths` — the folders the cleanup scans.
* `cleanup.ignore` — the folders inside them that are never touched.
* `cleanup.movesFiles` — whether the cleanup moves the files itself. It
  is off to begin with: a cleanup that moves files on its own is a
  cleanup that can lose files, and the user says so explicitly.

The **Run the Cleanup in the Rules File** item in the **Scan** menu runs
the cleanup again. The rule chooses the keeper, every other copy is
picked, and the files go to the Trash. The usual question before a move
is asked anyway.

A file that cannot be read is said so in the settings, and not ignored.
A rule whose name the app does not know does not stop the app: the app
keeps the setting it has.

## Pictures that look the same

Two pictures of the same thing are rarely the same file: one is a JPEG,
the other a HEIC, one was resized, one was edited. Byte-for-byte
comparison finds nothing there.

The app computes a **perceptual hash** of every picture: the picture is
made small, and every pixel is compared with the one to its right, which
gives sixty-four bits that say what the picture looks like rather than
what its bytes are. Two pictures of the same thing differ in few of those
bits.

* The **Find Similar Pictures** item in the **Actions** menu opens a sheet
  with the groups. Each group shows how far apart its pictures are, and
  how much space the extra copies take.
* The pictures are hashed in parallel on the machine's own cores, so a
  drive of photos is read at the speed of the disk.
* The **Pictures that look the same may differ by** setting says how many
  bits may differ. The default is six out of sixty-four: enough for a
  resized or re-encoded copy, not enough to call two different scenes the
  same picture.
* A group is a suggestion. The user decides which picture to keep, and
  the file that is kept is never moved.

## Empty folders

The **Find Empty Folders** item in the **Actions** menu opens a sheet
with the folders that hold nothing, anywhere below the folder that is
being looked at. A folder that holds nothing but other empty folders is
empty too, and is reported as well. Nothing is removed: the sheet shows
what would go, and the user removes the folders themselves.

## Scans on a timer

The app can put a **LaunchAgent** in place that runs the command-line
tool on a schedule — hourly, daily or weekly — without the app being
open. The results are written to
`~/Library/Logs/Sift/scheduled-scan.log`.

The agent is a small plist in `~/Library/LaunchAgents`, and it is
removed again by the same item in the settings that installed it.

## The languages of the app

Every string the user reads is in `app/Resources/Localizable.xcstrings`,
the catalog of the app. The strings of the views are found by the
compiler and are put into the catalog with:

```sh
xcrun xcstringstool sync app/Resources/Localizable.xcstrings \
    --stringsdata path/to/Objects-normal/arm64/*.stringsdata
```

The strings that the app builds itself — the names of the settings and
of the kinds — are looked up with `String(localized:)`, so that they are
found in the catalog as well.

The app ships in English. A translation is a `.lproj` folder in the
bundle, and `package.sh` compiles the catalog into `en.lproj` and
whatever else the catalog holds.

## The command-line tool

The app bundle carries a command-line tool in `Contents/Helpers`, and it
is also built on its own:

```sh
./build.sh          # builds core/target/debug/sift
```

| Command | What it does |
|---|---|
| `sift scan <folder>...` | Finds the duplicates and prints them. |
| `sift report <folder>...` | Prints what a scan would free. |
| `sift clean <folder>...` | Moves the extra copies to the Trash. `--dry-run` says what would go; `--yes` does it. |
| `sift empty-dirs <folder>...` | Prints the folders that hold nothing. |
| `sift similar <folder>...` | Prints the groups of pictures that look the same. `--distance` says how many bits may differ. |
| `sift version` | Prints the version. |

Every command takes `--json`, so that the output can be read by a
script, and `--min-size` and `--kind` to narrow the scan down.

## Packaging

```sh
./package.sh
```

This builds the release binary, makes the app bundle, signs it with an
ad-hoc signature and writes the DMG into `dist/`. The name of the DMG
carries the version, and the version is read from the app's own plist,
so that the two cannot drift apart.

The bundle holds the app in `Contents/MacOS/Sift` and the
command-line tool in `Contents/Helpers/sift`. The two are kept
apart because macOS filesystems are usually case-insensitive, and a
helper of the same name in the same folder would be the same file.

The icon of the app is drawn by `tools/make-icon.sh`, which writes the
PNG sizes that `iconutil` needs and makes `app/Resources/AppIcon.icns`.
The mark of the icon is two squares of the same size: the same file,
twice over. It is drawn in solid blocks of colour and not in thin
lines, because a line is a line of a pixel at the size of the Dock, and
the lines of a stack of sheets turn into a dark blob there.
The script is run by `package.sh` when the icon is not there yet, so it
can be drawn again after a change to `tools/make-icon.swift`:

```sh
./tools/make-icon.sh
```
