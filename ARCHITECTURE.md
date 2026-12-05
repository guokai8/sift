# Architecture

Sift is two programs in one product: a Rust core that does the
work, and a Swift app that draws it. They talk through one function.

## The shape

```
core/     Rust. The scan, the hashing, the safety rules, the log.
app/      Swift. The window, the model, the bridge.
```

Roughly 5900 lines of Rust and 1800 lines of Swift. The app has no
logic of its own: it reads a state and sends intents.

## One interface, not two

The core exposes a C ABI with three functions:

| Function | What it does |
|---|---|
| `ds_engine_open` | Opens the engine on a store path. |
| `ds_call` | Takes a JSON command, answers with JSON. |
| `ds_string_free` | Frees the answer. |

Everything else is JSON in both directions: the file list, the volume
list, the scan progress, the cleanup plan. There is no second interface
to keep in step, and no type that is defined twice.

The Swift side has one file that knows about this: `CoreBridge.swift`.
It turns a Swift dictionary into JSON, calls `ds_call`, and turns the
answer back into Swift values. Nothing else in the app knows that Rust
exists.

### The bridge

`CoreBridge.swift` does two things that are worth knowing about.

**It prunes empty optionals.** A Swift dictionary built as
`["search": searchText.isEmpty ? nil : searchText]` holds an
`Optional.none` boxed in an `Any`, and `JSONSerialization` refuses to
write it. `Core.sanitize` walks the value with `Mirror` reflection and
drops the optionals that hold nothing. Without it, a single empty
search field breaks every command.

**It does not keep the pointer.** The answer is owned by Rust and stays
valid until the next call. The bridge copies it into a `String`
immediately.

## The core

| Module | What it does |
|---|---|
| `volume` | Which volumes are mounted, and what their identity is. |
| `scanner` | The parallel walk that finds the files. |
| `metadata` | The identity of a file, and the metadata that makes two files with the same content non-equivalent. |
| `hashing` | The sampled hash, the whole-file hash, the byte comparison. |
| `duplicate` | The pipeline that puts those together. |
| `scheduler` | How many reads may be in flight on each device. |
| `browser` | The folder panel's directory listings. |
| `safety` | The rules that decide what may be moved to the Trash. |
| `storage` | The results and the operation log, in SQLite. |
| `ffi` | The C ABI the app calls. |

### The scan

The scanner walks the roots the user picked with `ignore`, which skips
the things that are never worth reading. The files it finds are handed
to the pipeline in `duplicate.rs`.

The roots are walked one by one, because the walk of `ignore` takes
one directory. A root that is inside another root is reached by the
walk of the outer root and is not walked again, so a file is reported
once, by the walk that owns it. A root that is a sibling of another
root is walked as well: a scan of two folders that finds the files of
only the first one misses half of what the user asked for.

The paths that are reported are the paths as the user wrote them, and
not the resolved ones. A file of `/var` is reported as `/var`, because
that is the path the user chose and the path they will move the file
from.

The pipeline has six stages, and each stage may throw files away but
none may add them:

1. **Size.** Files of different sizes cannot have the same content.
2. **Identity.** Files that are hard links of each other are one file
   with several names, not several copies.
3. **Sampled hash.** A hash of the first, the middle and the last
   64 KiB. Two files with different content almost always differ here.
4. **Full hash.** The hash of the whole file.
5. **Byte comparison.** The two files are read side by side and
   compared. This is the only stage that is exact.
6. **Metadata.** Two files with the same content but different resource
   forks are not interchangeable.

The order is the whole point. The cheap tests come first, so the
expensive ones run on as few files as possible. Stage 5 is the only
one that decides anything.

The stages before the last three can be left out, and the setting says
which ones. The **quick** way stops after the identity stage and puts
the files together by their name and their size: nothing is read at
all. The **sampled** way stops after the sampled hash, which reads the
head and the tail of the files that share a size and finds the copies
that were renamed. The **precise** way runs all of them and is the only
one that can promise that two files are the same. The sampled way is
the one the app starts with, because it finds the renamed copies and
it reads a small part of the disk.

A group is handed to the store as soon as it is decided, and the
pipeline never keeps it. The records of the files are dropped when the
walk is over, so the memory of the process is the size of one file's
metadata rather than the size of the whole disk.

### The read schedule

Hashing runs in parallel, but the parallelism is bounded per volume.
`scheduler.rs` classifies each volume as SSD or spinning disk from its
path and its filesystem, and gives each a different number of permits.
A mechanical disk read by sixteen threads at once is slower than one
read at a time, not sixteen times faster.

### The safety engine

` safety.rs` is the point of the app. Every real file move goes through
it: the GUI, the CLI and the FFI layer all call the same functions, and
none of them may move a file on its own.

The rules are described in `SAFETY.md`.

### The store

`storage.rs` keeps two things in one SQLite database: the results of
the last scan, and the log of what was done.

The results are written in one transaction, so a crash halfway through
leaves the previous results rather than half of the new ones. The log
holds the *intention* to move a file before the file is moved, so a
crash between the two leaves a trace.

The store is the only copy of the results. The pipeline hands each
group over as it is found, and a writer thread puts it in the store and
lets it go again: a scan of a whole drive finds hundreds of thousands
of groups, and holding all of them in the memory of the process costs
more than the walk of the disk did.

Because the store is the record of the scan, it has to hold what the
safety rules need to know about a file. The timestamps of the file are
written down with the nanoseconds and the status change time, so that a
file that was replaced between the scan and the move is caught: a check
against a half-known time is a check that cannot be trusted.

### The pages of the results

The app asks for a page of groups, and the core ranks the groups first
and takes the page of the ranking. The page is a page of *groups* and
not a page of rows: a group of three copies is three rows, so a page
of a hundred rows would hold thirty-odd groups and would cut the last
group of the page in half. The copies of a group are therefore read
after the groups of the page are chosen, and they come back next to
each other.

The filters — the search, the volume, the folder, the kind, the
extension and the smallest number of copies — are applied in SQL,
before the page is taken. A filter that is applied after the pages are
read gives empty pages, because the core would read a page of a hundred
groups and the app would throw most of them away.

The extension filter is a list of extensions, and the list is read by
`json_each`. The extension of a file is not read from the path with
`LIKE '%.' || extension`, because that would also match a name that
ends in the extension without a dot in front of it. The condition is
`lower(path) LIKE '%.' || extension`, which matches the extension and
nothing else. The list is a `NULL` when there is no filter, and the
condition tests for `NULL`, so that `json_each` is never called with a
value that is not a list.

The kind of the group is not the same thing as the extension of the
file: the kind says whether the metadata of the copies is the same,
and the extension says what the file is.

The order by name is the order of the name of the group, which is the
name of its first copy. It is not the order of the rows: the rows of
two groups can be interleaved, and a group whose rows are split up is a
group whose copies are lost.

### The buckets

The organize mode shows the duplicates in buckets instead of one group
at a time. A bucket is a set of groups that belong together: the
groups whose copies live in the same folder, or that share the same
name, or that are the same kind of file, or that are the same size.

The buckets are made of every group that matches, and not only of the
ones on the page of the list. A group that is on the second page of the
list is still in a bucket that is on the first page, or the user could
not reach it. This is the one place where the whole result set is
read, and it is read once, not once per bucket.

The buckets carry no groups of their own. They say how many groups,
how many files and how much space they hold, and the groups of a
bucket are read when the bucket is opened. A list of a thousand
buckets therefore costs a thousand rows and not a thousand groups.

The bucket of a group is the bucket of the group's first copy, and the
first copy is the smallest path of the group. The smallest path is the
same copy the order by name uses, so that the two orders agree.

The picking of a bucket is done by the core in one go, over every
bucket or over the one bucket that is named. A bucket is therefore
picked without being opened: the core reads the groups once and gives
back the files that are not the keepers, and the open bucket stays the
one that is open.

### The volume identity

A permission to clean a drive is for that drive, not for a path. The
core reads the drive's UUID from the filesystem itself
(`ATTR_VOL_UUID`), and the permission carries that UUID. A disk that is
unmounted and a different disk mounted in its place share a mount point
and a name; they do not share a UUID, and the permission does not
survive that.

## The app

| File | What it does |
|---|---|
| `AppModel.swift` | The state of the app, and the only thing that talks to the core. |
| `ContentView.swift` | The window: three panels and the toolbar. |
| `GroupListView.swift` | The list of duplicate groups. |
| `OrganizeView.swift` | The organize mode: the buckets and the groups of the open bucket. |
| `GroupDetailView.swift` | The files of the focused group, and the details panel. |
| `SidebarViews.swift` | The drives, the folders, and the scan status. |
| `QuickLook.swift` | The system's Quick Look panel, and the thumbnails. |
| `CoreBridge.swift` | The bridge to the core. |
| `DuplicateGroup.swift` | The shapes the core's answers are read into. |
| `GroupBucket.swift` | The shape a bucket is read into, and the ways of bucketing. |
| `Volume.swift` | The shape a volume is read into. |
| `CleanupRules.swift` | The rules file: the keeper rule, the exclusions and the recipe. |

`AppModel` is `@MainActor`. The scan runs on its own thread inside the
core, and the app watches it with a small async task that polls the
progress every 200 ms. A timer was the obvious choice and it was wrong:
a timer scheduled before the run loop runs never fires, and the scan is
started from the model's own initialiser.

### The strings

`Localizable.xcstrings` holds every string the user reads. The strings
of the views are found by the compiler, and the names of the settings
are looked up with `String(localized:)`, so that the two kinds of
string end up in the same place.

The key of a string with a value in it is the printf form of the
literal: the compiler writes `Put %@ back where it was` for
`Put \(name) back where it was`. The text of such a key is the same
form with the placeholders numbered, so that a translator can move them
around.

### The rules file

`~/Library/Application Support/Sift/rules.json` holds what the user
wants the app to do without asking. It has a keeper rule, a list of
paths to exclude, a list of kinds and a minimum size, and it may have a
recipe: a set of paths, a keeper rule, a list of paths to ignore, and
whether the recipe moves the files or only selects them.

The exclusions of the rules file are added to the exclusions of the
preferences for the next scan only. They are not written into the
preferences, so a scan of one folder with a rule does not change the
app for every later scan.

The recipe is a one-click cleanup: the app runs the same scan, applies
the same keeper rule and ignores the same paths, and the result is the
same set of groups every time.

### The undo of the undo

A move to the Trash is undone by putting the file back. The redo stack
holds the operations that were undone, and `Cmd+Shift+Z` puts the files
back into the Trash again. The stack is emptied when a new cleanup
moves files, because the files of the old operations are no longer where
the old operations left them.

## The window

Three panels: the drives and folders on the left, the duplicate groups
in the middle, the files of the focused group on the right. It is an
`HSplitView`, so the user decides the sizes.

The space bar opens the system's own Quick Look panel on the picked
files. The panel moves between the files with the arrow keys and closes
with the space bar or the escape key, because it is the system's panel
and it behaves the way the user expects.

## The tests

| Where | What it checks |
|---|---|
| `core/src/*.rs` | 61 unit tests, next to the code they test. |
| `app/Tests/` | 16 tests: the model, the bridge, the cleanup, the window. |
| `verify.sh` | The safety rules, end to end, on synthetic files. |

`WindowTests` builds the real window off screen and draws it into a
bitmap, so that the layout is checked and not only the logic.
