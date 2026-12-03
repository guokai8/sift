# Safety

The app moves files. That is the only dangerous thing it does, and
everything here is about doing it carefully.

## The rules

The rules live in `core/src/safety.rs`. They are enforced in the core,
not in the app: the GUI, the CLI and the FFI layer all call the same
functions, and none of them may move a file on its own.

### Nothing is deleted

Files are moved to the Trash with `FileManager.trashItem`. The app has
no code path that unlinks a file. A file in the Trash can be put back by
the user, from the Trash, without the app.

### A keeper is always kept

Every group keeps at least one copy. The user chooses the keeper, or the
first member of the group is used.

The keeper is checked again immediately before anything is moved. A
keeper that is on a disk that has gone, or that has been replaced, is not
a keeper, and nothing in that group is moved.

### The keeper's drive has to be online and allowed

A keeper on a disk that is not there cannot vouch for the copies. The
whole group is refused.

### The permission is for the drive, not for the path

The permission carries the drive's UUID, which the core reads from the
filesystem itself. A disk that is unmounted and a different disk mounted
in its place share a mount point and a name; they do not share a UUID,
and the permission does not survive that.

The UUID is read with `getattrlist` and `ATTR_VOL_UUID`. Where the
filesystem does not have a UUID, the device id is used instead.

### The file has to still be the file that was scanned

Right before the move, the file is checked again:

* its inode and device,
* its size,
* its modification time, to the nanosecond,
* its status change time, to the nanosecond,
* its content, compared with the keeper's, byte by byte.

A file that fails any of these is refused. The byte comparison is what
catches a file that was replaced by a different file of the same size
and the same timestamps.

### The intent is written before the move

The operation log holds the intention to move a file *before* the file
is moved. A crash between the two leaves a record of what was about to
happen, and the app can tell the user which files it does not know the
fate of.

The move is then recorded as done, with the path the file went to, or as
failed, with the reason.

### Anything unclear is a refusal

The engine fails closed. When the identity of a volume cannot be read,
the volume is treated as read-only and refused. When a file cannot be
read, it is refused. There is no path through the engine that moves a
file whose identity was not established.

## What is never touched

| Rule | Why |
|---|---|
| `/System`, `/Library`, `/Applications`, `/usr`, `/bin`, `/sbin`, `/opt`, `/dev` | The system's own files. |
| `/private/etc`, `/private/tmp`, `/private/var/db`, `/private/var/vm` | System state. |
| `~/Library`, `~/.Trash`, `~/.Trashes` | The user's own system folders. |
| Any `.app`, `.framework`, `.bundle`, `.photoslibrary`, `.dmg`, ... | The contents of a bundle are not independent files. |
| Any `.git`, `.svn`, `.hg`, `.bzr` | A repository's own objects. |
| A cloud placeholder | Reading it would download it from the network. |

The check is on the resolved path, not on the string, so a symbolic
link cannot be used to step past a protection. A file on the read-only
system volume of a mounted APFS container is protected by its
filesystem, not by its name.

## The two-phase transaction

```
1. plan_cleanup      what may be moved, and why the rest may not
2. prepare_cleanup   the intention is written to the log
3. trashItem         the file is moved to the Trash
4. record_done       the move is recorded, with the path it went to
```

Step 2 happens before step 3 on purpose. If the app crashes between
them, the log holds an operation in the state "intent", and the app can
tell the user that a file was about to be moved. The reverse order
would leave nothing behind.

A file that is moved is forgotten in the result set, and a group that
is left with fewer than two files is no longer a group of duplicates
and goes as well.

## What the user sees

The plan is shown before anything is moved. Every file that will not be
moved is listed with the reason:

* "the drive 2 has not been allowed for cleaning"
* "the drive 2 is read-only"
* "the drive 2 is not available"
* "the group 7 has no copy left to keep"
* "the copy that is kept of the group 7 is not available"
* "/path/to/file has changed since the scan"
* "/path/to/file no longer has the same content"
* "/path/to/file is a cloud placeholder and would be downloaded"

The reason is written in the core, so that every part of the app says
the same thing about the same file.

## The operation log

The log is a SQLite database in the app's support directory. It holds
what was intended, what was done, and where the file went. The app can
list it, and a file that was moved can be put back from it.

## The privacy

The app talks to nothing. There is no network code in the core and none
in the app. The results, the log and the scans stay on the machine.

The only files that are read are the ones the user points the app at,
and the only files that are written are the ones the user asks to be
moved.
