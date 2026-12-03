# Performance

The app is fast because it reads as little as possible, and because it
never reads the same thing twice.

## The two ways of matching

The app matches the files in one of two ways, and the user picks.

| Way | What it groups by | What it reads | Speed |
|---|---|---|---|
| **Quick** (the default) | The name and the size. | Nothing. | Sub-second. |
| **Precise** (opt-in) | The content of the file. | The candidates. | Seconds. |

### Quick

The files are put together by their name and their size. The name is
the name without the marks that a copy leaves on it, so that
`movie.mp4`, `movie (1).mp4` and `movie copy.mp4` are one group.

Nothing is read from the disk. The size and the name are in the
directory entry, and the grouping is done in the memory of the names.
The user looks at the list and tells the copies from the originals.

This is the default, because it is what most people want most of the
time: the name and the size of a file tell almost everything about it,
and the reading of the disk is what makes a duplicate finder slow.

### Precise

The files are put together by their content, byte for byte. It is
slower, and it is the answer when the name was changed on purpose.

## The pipeline

The pipeline in `core/src/duplicate.rs` narrows the files down in
stages, and each stage is much cheaper than the one after it:

| Stage | What it reads | How much |
|---|---|---|
| 1. Size | Nothing. | The size is in the directory entry. |
| 2. Identity | Nothing. | The inode is in the directory entry. |
| 3. Sample | The head and the tail, or the whole file when it is small. | 32 KiB per file. |
| 4. Whole hash | The whole file of the candidates that survived. | Once per file. |
| 5. Metadata | The extended attributes. | Small. |

Stage 1 is free: the size comes with the directory entry, so grouping
by it costs nothing beyond the grouping itself. On a typical drive,
90 % of files have a unique size and never leave stage 1.

Stage 3 reads the first 16 KiB and the last 16 KiB of the file, and
hashes them together. The head and the tail tell almost everything
about a file, and two files that differ cannot share a sample. A file
that is small enough is read whole in stage 3.

Stage 4 reads the whole file of the candidates that survived stage 3.
The hash of the whole file is the comparison: two files whose hash is
the same are the same file.

### A file is read once

The bytes of a file are read once. A small file is read whole in stage
3 and the bytes are compared as they come. A large file is read once
for the sample, and once in stage 4 for the whole hash.

Nothing is held in the memory while it is compared. The files are read
in chunks of 256 KiB and the chunks are compared as they come, so that
the memory of the comparison is a buffer and not the size of the file.
A group of twenty gigabytes costs twenty gigabytes of reading and a
buffer of memory.

## The memory

The memory of a scan is the memory of the list of the files, and the
size of the result. The work of the pipeline itself costs almost
nothing.

Measured on `/Applications`, which holds 398 562 files in 76 548
folders, on a Mac with ten cores:

| What | Memory | Time | Read |
|---|---|---|---|
| The walk | 131 MB | 2.4 s | 0 GB |
| Quick | +82 MB | 0.7 s | 0 GB |
| Precise | +35 MB | 9.2 s | 9.9 GB |

The Quick way reads nothing and finds the groups in three quarters of
a second. The Precise way finds the same files and costs the reading
of the disk, and it holds thirty-five megabytes more than the walk.

### What the memory went from

The pipeline used to hold the bytes of the files it compared:

| What | Before | After |
|---|---|---|
| The memory of the Precise pipeline | 428 MB | 35 MB |
| The memory of the Quick pipeline | 126 MB | 82 MB |
| The time of the Precise pipeline | 20.3 s | 9.2 s |

The memory went down by three changes:

- The files of a group are read in chunks and compared as they come.
  The pipeline used to read every file of a group whole, and the files
  of a scan of `/Applications` were 2.9 GB of bytes.
- The whole hash of a file is the comparison, and nothing is held
  while it is compared. The pipeline used to hold the copy of the
  representative of a group, and the copy of a group of large files was
  as big as the group.
- The fingerprint of a file is compared with the fingerprint of the
  first member of its group, and only the answer is kept. The
  fingerprints used to be kept in a map, and the map of a scan of four
  hundred thousand files was 78 MB.

### The memory of the window

The memory of the window is the memory of the results it shows, and it
does not grow with the size of the scan without a bound.

| What | Before | After |
|---|---|---|
| The window of a scan of `/` | 6.8 GB | 1.2 GB |

The memory went down by three changes:

- The tags of the files are read ahead for the files that are shown,
  and not for every copy of every group. The results of a scan of `/`
  are 868 786 groups, and reading the tags of every copy of every
  group is millions of reads of the disk.
- The registry of the files that have been read is kept to forty
  thousand files. The registry used to hold every file of every group
  that had been read.
- The plan of a cleanup reads the groups of the picked files and not
  all the groups of the scan. The plan is made every time the user
  presses the cleanup button.

## The reading of the disk

The reading is bounded by the number of files, and not by the size of
the disk: a file is never read more than 32 KiB before its content has
been ruled out.

The reading of the Quick way is nothing at all.

The reading of the Precise way of `/Applications` is 9.9 GB, of which
3.1 GB is the sample of the files that share a size and 6.2 GB is the
whole hash of the files that survived the sample.

## The walk

The walk of the directories is the part that touches every file, and it
reads nothing but the directory entries. It is done with the reads of
the disk in flight, and the number of them grows with the number of
cores.

## The scrolling of the results

A scan of a big folder finds tens of thousands of groups, and the list
of them has to be scrolled. The list is lazy: only the rows that are
on the screen are made. The making of a row is what has to be cheap.

### What a row does

A row reads four things: the picture of the file, the tags of the
copies, the name of the drive, and the size. Three of the four used to
be read from the disk or made again on every draw.

| What | Before | Now |
|---|---|---|
| The picture | A cache of its own for every row. | One cache for the whole window. |
| The tags | Read from the disk on every draw. | Read once, off the main thread, when the page is loaded. |
| The name of the drive | A search of the list of the drives. | A map, made once. |
| The size | A new formatter for every size. | One formatter, behind a lock. |

The picture was the worst of them. One picture takes 16 ms to make, and
a cache of its own for every row meant that a hundred rows made a
hundred pictures again and again while the list was scrolled.

### The measured cost

| Work | Before | Now |
|---|---|---|
| The tags of 300 copies, one draw | 3.6 ms | 0 ms |
| The picture of a file | 16 ms, made again for every row | Made once for the whole window |

### The result

On 8,000 groups and 16,000 files:

| | Before | Now |
|---|---|---|
| The scrolling | The window froze. | Smooth. |
| The memory | — | 129 MB, and it does not grow while the list is scrolled. |
| The CPU of the scroll | — | None that the system can see. |

The list of the results holds a hundred groups at a time, and the next
hundred are read when the user asks for them. Reading more does not
make the window slower: the groups that are on the screen are not made
again.
