//! The persistent store.
//!
//! Two things live in SQLite: the results of a scan, and the log of what
//! was done to the user's files.
//!
//! The results are stored rather than held in memory, because a scan of
//! a million files produces more data than should sit in RAM, and because
//! the UI reads them page by page. The log is stored because it has to
//! outlive a crash: a file that was moved to the Trash and whose record
//! was lost is a file nobody can restore.

use std::path::{Path, PathBuf};

use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};

use crate::duplicate::DuplicateGroup;
use crate::metadata::FileMeta;
use crate::volume::VolumeIdentity;

/// The version of the store's schema.
///
/// A store written by a different version is rejected rather than read,
/// because a row that means something else is worse than no row.
pub const SCHEMA_VERSION: i64 = 4;

/// A row of a duplicate group.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StoredMember {
    /// The path of the file.
    pub path: PathBuf,
    /// The volume the file lives on.
    pub volume: u32,
    /// The logical size.
    pub size: u64,
    /// The modification time.
    pub mtime: i64,
    /// The nanosecond part of the modification time.
    pub mtime_ns: i64,
    /// The status change time.
    pub ctime: i64,
    /// The nanosecond part of the status change time.
    pub ctime_ns: i64,
    /// The inode.
    pub ino: u64,
    /// The device.
    pub dev: u64,
    /// The number of hard links.
    pub nlink: u64,
    /// Whether this member is a hard link of another member.
    pub hard_link: bool,
    /// The verification state.
    pub verification: String,
    /// Whether the user chose this file as the keeper.
    pub keeper: bool,
}

/// A stored duplicate group.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StoredGroup {
    /// The id of the group.
    pub id: u64,
    /// The logical size of one copy.
    pub size: u64,
    /// The content hash, as hex.
    pub hash: String,
    /// Whether the members have identical metadata.
    pub identical_metadata: bool,
    /// The members.
    pub members: Vec<StoredMember>,
}

/// A page of groups.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GroupPage {
    /// The groups on this page.
    pub groups: Vec<StoredGroup>,
    /// The total number of groups.
    pub total: u64,
    /// The total duplicated data in bytes.
    pub duplicate_data: u64,
    /// The total number of files in the groups.
    pub files: u64,
}

/// A bucket of groups that belong together.
///
/// A bucket is a set of groups whose copies live in the same folder, or
/// that share the same name, or that are the same kind of file, or that
/// are the same size. It is what the organize mode shows: one bucket
/// at a time, so that the user can decide about a handful of files and
/// not about six thousand at once.
///
/// The bucket does not hold its groups. The groups are read when the
/// bucket is opened, so that a list of a thousand buckets does not
/// cost a thousand groups' worth of memory.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GroupBucket {
    /// The key of the bucket.
    ///
    /// The key is what the bucket is grouped by: a folder path, a file
    /// name, a kind or a band of size.
    pub key: String,
    /// The label shown for the bucket.
    pub label: String,
    /// The number of groups in the bucket.
    pub groups: u64,
    /// The number of files in the bucket.
    pub files: u64,
    /// The data that can be freed in the bucket.
    pub duplicate_data: u64,
}

/// The buckets of a query, with the totals of everything that matched.
///
/// The totals are of every bucket, not only of the ones on this page:
/// the user sees how much there is before it has been paged through.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BucketPage {
    /// The buckets on this page.
    pub buckets: Vec<GroupBucket>,
    /// The number of buckets that match.
    pub total_buckets: u64,
    /// The number of files in all the buckets.
    pub total_files: u64,
    /// The data that can be freed in all the buckets.
    pub total_duplicate_data: u64,
}

/// The store.
pub struct Store {
    connection: Connection,
    /// The file the store lives in.
    ///
    /// The file is kept so that a second connection to it can be
    /// opened. A scan writes its results on a thread of its own, and
    /// that thread holds the write of the file for as long as it
    /// writes. A second connection lets the window read the results
    /// while the scan is still going.
    path: Option<PathBuf>,
}

/// Opens or creates the store at a path.
pub fn open(path: &Path) -> rusqlite::Result<Store> {
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let connection = Connection::open(path)?;
    let store = Store {
        connection: prepare(connection),
        path: Some(path.to_path_buf()),
    };
    store.migrate()?;
    Ok(store)
}

/// Opens a store in memory, for the tests.
pub fn open_in_memory() -> rusqlite::Result<Store> {
    let connection = Connection::open_in_memory()?;
    let store = Store {
        connection: prepare(connection),
        path: None,
    };
    store.migrate()?;
    Ok(store)
}

/// Adds the functions the queries use to a connection.
///
/// SQLite has no way of finding the last slash of a path, and the
/// buckets are made of the folder and of the name of the first copy of
/// a group. The function that turns a string round is added here, so
/// that the queries can find the last slash of a path.
fn prepare(connection: Connection) -> Connection {
    connection
        .create_scalar_function("reverse", 1, rusqlite::functions::FunctionFlags::SQLITE_UTF8, |value| {
            let text: String = value.get(0)?;
            Ok(text.chars().rev().collect::<String>())
        })
        .expect("the reverse function is added");
    connection
}

impl Store {
    /// Creates the schema.
    fn migrate(&self) -> rusqlite::Result<()> {
        self.connection.pragma_update(None, "journal_mode", "WAL")?;
        self.connection
            .pragma_update(None, "synchronous", "NORMAL")?;
        self.connection.pragma_update(None, "foreign_keys", "ON")?;
        self.connection.execute_batch(
            "CREATE TABLE IF NOT EXISTS meta (
                key   TEXT PRIMARY KEY,
                value TEXT NOT NULL
             );
             CREATE TABLE IF NOT EXISTS groups (
                id                INTEGER PRIMARY KEY,
                size              INTEGER NOT NULL,
                hash              TEXT    NOT NULL,
                identical_metadata INTEGER NOT NULL,
                keeper_path       TEXT,
                first_path        TEXT    NOT NULL DEFAULT '',
                copies            INTEGER NOT NULL DEFAULT 0
             );
             CREATE TABLE IF NOT EXISTS members (
                group_id     INTEGER NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
                path         TEXT    NOT NULL,
                volume       INTEGER NOT NULL,
                size         INTEGER NOT NULL,
                mtime        INTEGER NOT NULL,
                ino          INTEGER NOT NULL,
                dev          INTEGER NOT NULL,
                nlink        INTEGER NOT NULL,
                hard_link    INTEGER NOT NULL,
                verification TEXT    NOT NULL,
                keeper       INTEGER NOT NULL DEFAULT 0,
                keeper_manual INTEGER NOT NULL DEFAULT 0,
                mtime_ns     INTEGER NOT NULL DEFAULT 0,
                ctime        INTEGER NOT NULL DEFAULT 0,
                ctime_ns     INTEGER NOT NULL DEFAULT 0
             );
             CREATE INDEX IF NOT EXISTS members_group ON members(group_id);
             CREATE INDEX IF NOT EXISTS members_path  ON members(path);
             CREATE TABLE IF NOT EXISTS operations (
                id             INTEGER PRIMARY KEY AUTOINCREMENT,
                batch_id       TEXT NOT NULL,
                original_path  TEXT NOT NULL,
                volume_uuid    TEXT,
                volume_fsid    INTEGER,
                dev            INTEGER,
                ino            INTEGER,
                size           INTEGER,
                hash           TEXT,
                keeper_path    TEXT,
                trash_path     TEXT,
                state          TEXT NOT NULL,
                failure        TEXT,
                created_at     INTEGER NOT NULL,
                finished_at    INTEGER
             );
             CREATE INDEX IF NOT EXISTS operations_batch ON operations(batch_id);
            ",
        )?;

        let version: Option<String> = self
            .connection
            .query_row(
                "SELECT value FROM meta WHERE key = 'schema_version'",
                [],
                |row| row.get(0),
            )
            .optional()?;

        if let Some(version) = version {
            if version != SCHEMA_VERSION.to_string() {
                // An older store is brought up to date, as long as the
                // way it is written is known. A store that was written
                // by a version whose shape is not known is refused.
                self.migrate_from(&version)?;
                self.make_group_indexes()?;
                return Ok(());
            }
            return Ok(());
        }

        self.connection.execute(
            "INSERT OR REPLACE INTO meta(key, value) VALUES ('schema_version', ?1)",
            params![SCHEMA_VERSION.to_string()],
        )?;

        self.make_group_indexes()?;

        Ok(())
    }

    /// Opens a second connection to the same file.
    ///
    /// The scan writes its results on a thread of its own, and that
    /// thread holds the write of the file for as long as it writes. A
    /// second connection lets the window read the results while the
    /// scan is still going: the read of the file is not held up by the
    /// write of it.
    ///
    /// The second connection reads the file as it is at the moment of
    /// the read. It does not see the rows of the write that is still
    /// going, because those rows are in the log and not in the file.
    /// That is what the window wants: the results of the scan that is
    /// over are read after the scan is over.
    ///
    /// A store in the memory of the process has no file, and there is
    /// no second connection to it.
    pub fn open_second(&self) -> rusqlite::Result<Store> {
        let Some(path) = self.path.as_ref() else {
            return Err(rusqlite::Error::InvalidParameterName(
                "a store in the memory of the process has no second connection".to_string(),
            ));
        };

        let connection = Connection::open(path)?;
        let store = Store {
            connection: prepare(connection),
            path: Some(path.clone()),
        };

        // The two sides of the file wait for one another instead of
        // failing at once. A scan that is writing and a window that is
        // reading are two sides of the same file, and the reader waits
        // a moment rather than telling the user that the store is busy.
        store
            .connection
            .busy_timeout(std::time::Duration::from_secs(10))?;

        Ok(store)
    }

    /// Creates the indexes of the groups.
    ///
    /// The indexes are made after the migration and not with the
    /// tables: a store that was written by an older version has a
    /// table of groups without the columns the indexes are made of, and
    /// an index on a column that is not there yet is refused.
    fn make_group_indexes(&self) -> rusqlite::Result<()> {
        self.connection.execute_batch(
            "CREATE INDEX IF NOT EXISTS groups_copies ON groups(copies);
             CREATE INDEX IF NOT EXISTS groups_first_path ON groups(first_path);
             CREATE INDEX IF NOT EXISTS groups_size ON groups(size);
            ",
        )
    }

    /// Brings an older store up to the current shape.
    ///
    /// The results of a scan are thrown away: they are the results of
    /// the last scan, and the next scan makes them again. The log of
    /// what was done is kept: it has to outlive a crash, and it is the
    /// only record that a file was moved.
    fn migrate_from(&self, from: &str) -> rusqlite::Result<()> {
        let from: i64 = from.parse().map_err(|_| {
            rusqlite::Error::InvalidParameterName(
                format!("store schema {from} is not a number"),
            )
        })?;

        match from {
            // Version 1 had no column for a keeper that was chosen by
            // hand. The column is added, and the keepers that are there
            // are marked as manual, because they were all chosen by
            // hand in that version.
            1 => {
                // The column is added only when it is not there yet.
                // A store that was created by this version has it
                // already, because the table is created above.
                if !self.has_column("members", "keeper_manual")? {
                    self.connection.execute(
                        "ALTER TABLE members ADD COLUMN keeper_manual INTEGER NOT NULL DEFAULT 0",
                        [],
                    )?;
                }
                self.connection
                    .execute("UPDATE members SET keeper_manual = 1 WHERE keeper = 1", [])?;
            }
            // Version 2 had no column for the path of the first copy of
            // a group and none for the number of the copies.
            //
            // The two columns are the answer to a question that every
            // query had to work out for itself: the path of the first
            // copy is the smallest path of the group, and the number of
            // copies is the number of different files in it. The
            // question was asked over every member of every group, and
            // the answer was worked out again for every query. The
            // answers are written down once, when the results are
            // stored, and the queries read them.
            //
            // The results of the last scan are kept: the answers are
            // worked out from the members that are already there.
            2 => {
                if !self.has_column("groups", "first_path")? {
                    self.connection.execute(
                        "ALTER TABLE groups ADD COLUMN first_path TEXT NOT NULL DEFAULT ''",
                        [],
                    )?;
                }
                if !self.has_column("groups", "copies")? {
                    self.connection.execute(
                        "ALTER TABLE groups ADD COLUMN copies INTEGER NOT NULL DEFAULT 0",
                        [],
                    )?;
                }
                self.connection.execute(
                    "UPDATE groups SET
                        first_path = COALESCE(
                            (SELECT MIN(m.path) FROM members m WHERE m.group_id = groups.id), ''),
                        copies = COALESCE(
                            (SELECT COUNT(DISTINCT m.ino || ':' || m.dev)
                             FROM members m WHERE m.group_id = groups.id), 0)",
                    [],
                )?;
            }
            // Version 3 kept only the seconds of the timestamps of a
            // file. The nanoseconds and the status change time are
            // needed to tell a file that was replaced from one that was
            // not, and they are added here.
            //
            // The results of the last scan are thrown away: the times
            // that are in the old rows are the seconds of a file that
            // may have changed since, and a check against a half-known
            // time is a check that cannot be trusted.
            3 => {
                self.connection.execute("DELETE FROM members", [])?;
                self.connection.execute("DELETE FROM groups", [])?;
            }
            _ => {
                return Err(rusqlite::Error::InvalidParameterName(
                    format!("store schema {from} cannot be brought up to date"),
                ));
            }
        }

        // Every store that is older than version 4 gets the columns of
        // the timestamps, and its results are thrown away. The times of
        // an old row are the seconds of a file that may have changed
        // since, and a check against a half-known time is a check that
        // cannot be trusted.
        if from < 4 {
            for column in ["mtime_ns", "ctime", "ctime_ns"] {
                if !self.has_column("members", column)? {
                    self.connection.execute(
                        &format!("ALTER TABLE members ADD COLUMN {column} INTEGER NOT NULL DEFAULT 0"),
                        [],
                    )?;
                }
            }
            self.connection.execute("DELETE FROM members", [])?;
            self.connection.execute("DELETE FROM groups", [])?;
        }

        self.connection.execute(
            "INSERT OR REPLACE INTO meta(key, value) VALUES ('schema_version', ?1)",
            params![SCHEMA_VERSION.to_string()],
        )?;

        Ok(())
    }

    /// Whether a table has a column.
    fn has_column(&self, table: &str, column: &str) -> rusqlite::Result<bool> {
        let mut statement = self
            .connection
            .prepare(&format!("PRAGMA table_info({table})"))?;

        let rows = statement.query_map([], |row| row.get::<_, String>(1))?;

        for name in rows {
            if name? == column {
                return Ok(true);
            }
        }

        Ok(false)
    }

    /// Removes the results of the previous scan.
    pub fn clear_results(&self) -> rusqlite::Result<()> {
        self.connection.execute("DELETE FROM members", [])?;
        self.connection.execute("DELETE FROM groups", [])?;
        Ok(())
    }

    /// Writes a set of groups.
    ///
    /// The write is one transaction: a crash halfway through leaves the
    /// previous results, not half of the new ones.
    pub fn store_groups(&self, groups: &[DuplicateGroup]) -> rusqlite::Result<()> {
        let mut writer = self.group_writer()?;

        for group in groups {
            writer.write(group)?;
        }

        writer.commit()
    }

    /// Starts writing groups one at a time.
    ///
    /// The groups of a scan of a whole drive are hundreds of thousands
    /// of them, and they are written down as they are found. The whole
    /// set is not held in the memory of the process while it is
    /// written.
    ///
    /// The write is one transaction: a crash halfway through leaves the
    /// previous results, not half of the new ones.
    pub fn group_writer(&self) -> rusqlite::Result<GroupWriter<'_>> {
        let transaction = self.connection.unchecked_transaction()?;

        transaction.execute("DELETE FROM members", [])?;
        transaction.execute("DELETE FROM groups", [])?;

        let insert_group = self.connection.prepare_cached(
            "INSERT INTO groups(id, size, hash, identical_metadata, keeper_path,
                                first_path, copies)
             VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?6)",
        )?;

        let insert_member = self.connection.prepare_cached(
            "INSERT INTO members(group_id, path, volume, size, mtime, ino, dev, nlink,
                                 hard_link, verification, keeper, mtime_ns, ctime, ctime_ns)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0, ?11, ?12, ?13)",
        )?;

        Ok(GroupWriter {
            transaction,
            insert_group,
            insert_member,
        })
    }

    /// Reads a page of groups.
    ///
    /// The page is filtered and sorted in SQL, so the memory the UI holds
    /// is the page and not the whole result set.
    ///
    /// The page is a page of *groups*, not a page of rows. A group of
    /// three copies is three rows, and a page of a hundred rows would
    /// hold thirty-odd groups and would cut one of them in half. The
    /// groups are ranked first, and the rows of the groups that made the
    /// page are read afterwards.
    pub fn query_groups(&self, query: &GroupQuery) -> rusqlite::Result<GroupPage> {
        let filter = Filter {
            search: query.search.as_ref().map(|s| s.to_lowercase()),
            volume: query.volume,
            identical: match query.kind.as_deref() {
                Some("identical") => Some(true),
                Some("metadata_differs") => Some(false),
                _ => None,
            },
            folder: query.folder.as_deref().map(|f| {
                // The folder is a prefix of the paths of the files, and
                // the paths are the paths as they are written, so the
                // folder is used as it is written as well. A folder of
                // /var is a prefix of /var/... and not of
                // /private/var/....
                if f.ends_with('/') {
                    f.to_string()
                } else {
                    format!("{f}/")
                }
            }),
            min_copies: query.min_copies,
            extensions: query.extensions.clone(),
        };

        let total: u64 = self.count_groups(&filter)?;
        let duplicate_data: u64 = self.connection.query_row(
            "SELECT COALESCE(SUM(g.size * (g.copies - 1)), 0)
             FROM groups g
             WHERE g.copies >= ?3
               AND (?1 IS NULL OR EXISTS (
                     SELECT 1 FROM members s
                     WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?1 || '%'))
               AND (?2 IS NULL OR EXISTS (
                     SELECT 1 FROM members v
                     WHERE v.group_id = g.id AND v.volume = ?2))
               AND (?4 IS NULL OR g.identical_metadata = ?4)
               AND (?5 IS NULL OR EXISTS (
                     SELECT 1 FROM members f
                     WHERE f.group_id = g.id AND f.path LIKE ?5 || '%' ESCAPE '\\'))
               AND (?6 IS NULL OR EXISTS (
                     SELECT 1 FROM members x
                     WHERE x.group_id = g.id
                       AND EXISTS (SELECT 1 FROM json_each(?6) j
                                   WHERE lower(x.path) LIKE '%.' || j.value
                                      OR (j.value = 'no extension'
                                          AND lower(x.path) NOT LIKE '%.%'))))",
            params![
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.min_copies as i64,
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
            ],
            |row| row.get(0),
        )?;

        let files: u64 = self.connection.query_row(
            "SELECT COUNT(*)
             FROM members m
             WHERE m.group_id IN (SELECT id FROM groups WHERE copies >= ?3)
               AND (?1 IS NULL OR EXISTS (
                     SELECT 1 FROM members s
                     WHERE s.group_id = m.group_id AND lower(s.path) LIKE '%' || ?1 || '%'))
               AND (?2 IS NULL OR EXISTS (
                     SELECT 1 FROM members v
                     WHERE v.group_id = m.group_id AND v.volume = ?2))
               AND (?4 IS NULL OR (
                     SELECT g.identical_metadata FROM groups g WHERE g.id = m.group_id) = ?4)
               AND (?5 IS NULL OR m.path LIKE ?5 || '%' ESCAPE '\\')
               AND (?6 IS NULL OR EXISTS (
                     SELECT 1 FROM json_each(?6) j
                     WHERE lower(m.path) LIKE '%.' || j.value
                        OR (j.value = 'no extension'
                            AND lower(m.path) NOT LIKE '%.%')))",
            params![
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.min_copies as i64,
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
            ],
            |row| row.get::<_, u64>(0),
        )?;

        // The order of the groups. Every one of them ends with the id,
        // so that the order is the same on every run.
        //
        // The order by name is the order of the name of the group, which
        // is the name of its first copy. It is not the order of the
        // rows: the rows of two groups can be interleaved, and a group
        // whose rows are split up is a group whose copies are lost.
        //
        // The name of a group is the path of its first copy, and the
        // path of the first copy is the smallest path of the group.
        // The order the groups are in. The order that shows the most
        // interesting groups first is the one that is used by default.
        //
        // The direction is the other way round when the user asks for
        // it. The id is always at the end, so that two groups of the
        // same size keep the same order on every run.
        let direction = if query.descending { "ASC" } else { "DESC" };
        let order = match query.sort.as_str() {
            "size" => format!("g.size {direction}, g.id ASC"),
            "copies" => format!("g.copies {direction}, g.id ASC"),
            "freed" => format!("g.size * (g.copies - 1) {direction}, g.id ASC"),
            "name" => format!("g.first_path ASC, g.id ASC"),
            _ => "g.id ASC".to_string(),
        };

        // The groups are ranked, the page of the ranking is taken, and
        // the copies of the groups on that page are read. The copies of
        // one group are next to each other, because the rows are read
        // in the order of the ranking and then in the order of the
        // path.
        let sql = format!(
            "WITH ranked AS (
                 SELECT g.id, g.size, g.hash, g.identical_metadata, g.keeper_path,
                        ROW_NUMBER() OVER (ORDER BY {order}) AS rn
                 FROM groups g
                 WHERE g.copies >= ?3
                   AND (?1 IS NULL OR EXISTS (
                         SELECT 1 FROM members s
                         WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?1 || '%'))
                   AND (?2 IS NULL OR EXISTS (
                         SELECT 1 FROM members v
                         WHERE v.group_id = g.id AND v.volume = ?2))
                   AND (?4 IS NULL OR g.identical_metadata = ?4)
                   AND (?7 IS NULL OR EXISTS (
                         SELECT 1 FROM members f
                         WHERE f.group_id = g.id AND f.path LIKE ?7 || '%' ESCAPE '\\'))
                   AND (?8 IS NULL OR EXISTS (
                         SELECT 1 FROM members x
                         WHERE x.group_id = g.id
                           AND EXISTS (SELECT 1 FROM json_each(?8) j
                                       WHERE lower(x.path) LIKE '%.' || j.value
                                          OR (j.value = 'no extension'
                                              AND lower(x.path) NOT LIKE '%.%')))))
             SELECT r.id, r.size, r.hash, r.identical_metadata, r.keeper_path,
                    m.path, m.volume, m.size, m.mtime, m.ino, m.dev, m.nlink,
                    m.hard_link, m.verification, m.keeper, m.mtime_ns, m.ctime, m.ctime_ns
             FROM ranked r
             JOIN members m ON m.group_id = r.id
             WHERE r.rn > ?5 AND r.rn <= ?5 + ?6
             ORDER BY r.rn, m.path"
        );

        let mut statement = self.connection.prepare(&sql)?;

        let rows = statement.query_map(
            params![
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.min_copies as i64,
                filter.identical.map(|b| b as i64),
                query.offset as i64,
                query.limit as i64,
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
            ],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, i64>(3)?,
                    row.get::<_, Option<String>>(4)?,
                    row.get::<_, String>(5)?,
                    row.get::<_, i64>(6)?,
                    row.get::<_, i64>(7)?,
                    row.get::<_, i64>(8)?,
                    row.get::<_, i64>(9)?,
                    row.get::<_, i64>(10)?,
                    row.get::<_, i64>(11)?,
                    row.get::<_, i64>(12)?,
                    row.get::<_, String>(13)?,
                    row.get::<_, i64>(14)?,
                    row.get::<_, i64>(15)?,
                    row.get::<_, i64>(16)?,
                    row.get::<_, i64>(17)?,
                ))
            },
        )?;

        let mut groups: Vec<StoredGroup> = Vec::new();
        for row in rows {
            let (
                id,
                size,
                hash,
                identical,
                _keeper_path,
                path,
                volume,
                member_size,
                mtime,
                ino,
                dev,
                nlink,
                hard_link,
                verification,
                keeper,
                mtime_ns,
                ctime,
                ctime_ns,
            ) = row?;

            let member = StoredMember {
                path: text_to_path(&path),
                volume: volume as u32,
                size: member_size as u64,
                mtime,
                mtime_ns,
                ctime,
                ctime_ns,
                ino: ino as u64,
                dev: dev as u64,
                nlink: nlink as u64,
                hard_link: hard_link != 0,
                verification,
                keeper: keeper != 0,
            };

            // The rows of one group are next to each other, because the
            // query orders them that way. The check is kept, because a
            // group that lost a copy would be a group that the safety
            // rules cannot reason about.
            match groups.last_mut() {
                Some(last) if last.id == id as u64 => last.members.push(member),
                _ => {
                    groups.push(StoredGroup {
                        id: id as u64,
                        size: size as u64,
                        hash,
                        identical_metadata: identical != 0,
                        members: vec![member],
                    });
                }
            }
        }

        Ok(GroupPage {
            groups,
            total,
            duplicate_data,
            files,
        })
    }

    /// Counts the groups that pass a filter.
    fn count_groups(&self, filter: &Filter) -> rusqlite::Result<u64> {
        self.connection.query_row(
            "SELECT COUNT(*) FROM groups g
             WHERE g.copies >= ?3
               AND (?1 IS NULL OR EXISTS (
                     SELECT 1 FROM members s
                     WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?1 || '%'))
               AND (?2 IS NULL OR EXISTS (
                     SELECT 1 FROM members v
                     WHERE v.group_id = g.id AND v.volume = ?2))
               AND (?4 IS NULL OR g.identical_metadata = ?4)
               AND (?5 IS NULL OR EXISTS (
                     SELECT 1 FROM members f
                     WHERE f.group_id = g.id AND f.path LIKE ?5 || '%' ESCAPE '\\'))
               AND (?6 IS NULL OR EXISTS (
                     SELECT 1 FROM members x
                     WHERE x.group_id = g.id
                       AND EXISTS (SELECT 1 FROM json_each(?6) j
                                   WHERE lower(x.path) LIKE '%.' || j.value
                                      OR (j.value = 'no extension'
                                          AND lower(x.path) NOT LIKE '%.%'))))",
            params![
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.min_copies as i64,
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
            ],
            |row| row.get(0),
        )
    }

    /// The groups that belong together, bucket by bucket.
    ///
    /// The groups are put in a bucket by the folder their copies are in,
    /// or by their name, or by their kind, or by their size. A group
    /// whose copies are in several folders is in the bucket of its first
    /// copy, so that every group is in exactly one bucket and no group
    /// is shown twice.
    ///
    /// The buckets are the unit of the organize mode: one bucket at a
    /// time, so that the user decides about a handful of files and not
    /// about thousands.
    ///
    /// The buckets do not carry their groups. The groups are read when
    /// the bucket is opened.
    pub fn query_buckets(&self, query: &BucketQuery) -> rusqlite::Result<BucketPage> {
        let filter = Filter {
            search: query.search.as_ref().map(|s| s.to_lowercase()),
            volume: query.volume,
            identical: match query.kind.as_deref() {
                Some("identical") => Some(true),
                Some("metadata_differs") => Some(false),
                _ => None,
            },
            folder: query.folder.as_deref().map(|f| {
                if f.ends_with('/') {
                    f.to_string()
                } else {
                    format!("{f}/")
                }
            }),
            min_copies: query.min_copies,
            extensions: query.extensions.clone(),
        };

        // The buckets are counted in the database and not in Rust.
        //
        // Every group that passes the filter is read when the buckets
        // are made in Rust, and the result set of a scan of a whole
        // drive is hundreds of thousands of groups. The count of the
        // groups, the files and the space of every bucket comes from
        // one query, and the paths of the groups are never read.
        let bucket = bucket_sql(&query.by);

        let sql = format!(
            "WITH filtered AS (
                 SELECT g.copies, g.size, {bucket} AS bucket
                 FROM groups g
                 WHERE g.copies >= ?1
                   AND (?2 IS NULL OR EXISTS (
                         SELECT 1 FROM members s
                         WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?2 || '%'))
                   AND (?3 IS NULL OR EXISTS (
                         SELECT 1 FROM members v
                         WHERE v.group_id = g.id AND v.volume = ?3))
                   AND (?4 IS NULL OR g.identical_metadata = ?4)
                   AND (?5 IS NULL OR EXISTS (
                         SELECT 1 FROM members f
                         WHERE f.group_id = g.id AND f.path LIKE ?5 || '%' ESCAPE '\\'))
                   AND (?6 IS NULL OR EXISTS (
                         SELECT 1 FROM members x
                         WHERE x.group_id = g.id
                           AND EXISTS (SELECT 1 FROM json_each(?6) j
                                       WHERE lower(x.path) LIKE '%.' || j.value
                                          OR (j.value = 'no extension'
                                              AND lower(x.path) NOT LIKE '%.%'))))
             )
             SELECT bucket, COUNT(*) AS groups,
                    SUM(copies) AS files,
                    SUM(size * (copies - 1)) AS duplicate_data
             FROM filtered GROUP BY bucket"
        );

        let mut statement = self.connection.prepare(&sql)?;

        let rows = statement.query_map(
            params![
                filter.min_copies as i64,
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
            ],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, i64>(2)?,
                    row.get::<_, i64>(3)?,
                ))
            },
        )?;

        let mut buckets: Vec<GroupBucket> = Vec::new();

        for row in rows {
            let (key, groups, files, duplicate_data) = row?;
            buckets.push(GroupBucket {
                label: bucket_label_of(&key, &query.by),
                key,
                groups: groups as u64,
                files: files as u64,
                duplicate_data: duplicate_data as u64,
            });
        }

        // The order of the buckets.
        //
        // The buckets with the most space to free come first by
        // default: the user gets the most out of the first ones. The
        // user can ask for the other way round, and for the order by
        // the number of files or by the number of groups.
        //
        // The biggest ones come first, the same way the groups do.
        // The order is turned over when the user asks for it. The key
        // is always the last, so that two buckets that are the same
        // keep the same order on every run.
        let sort = query.sort.as_str();
        let reversed = query.descending;
        buckets.sort_by(|a, b| {
            let primary = match sort {
                "files" => a.files.cmp(&b.files),
                "groups" => a.groups.cmp(&b.groups),
                // The name is the name: it is not turned over.
                "name" => a.label.cmp(&b.label),
                _ => a.duplicate_data.cmp(&b.duplicate_data),
            };
            let primary = match sort {
                "name" => primary,
                _ if reversed => primary,
                _ => primary.reverse(),
            };
            primary.then_with(|| a.key.cmp(&b.key))
        });

        // The totals are of every bucket, not only of the ones on this
        // page: the user sees how much there is before it has been
        // paged through.
        let total_files: u64 = buckets.iter().map(|bucket| bucket.files).sum();
        let total_duplicate_data: u64 = buckets.iter().map(|bucket| bucket.duplicate_data).sum();
        let total_buckets = buckets.len() as u64;

        Ok(BucketPage {
            buckets: buckets
                .into_iter()
                .skip(query.offset as usize)
                .take(query.limit as usize)
                .collect(),
            total_buckets,
            total_files,
            total_duplicate_data,
        })
    }

    /// The groups of one bucket.
    ///
    /// The groups are read one bucket at a time, so that the whole
    /// result set is not held in memory at once.
    ///
    /// The groups are read one page at a time. A bucket can hold tens
    /// of thousands of groups, and the list of them is drawn a few rows
    /// at a time: reading them all for every page means that the
    /// window is busy for half a second each time the list is scrolled
    /// to the end.
    pub fn bucket_groups(
        &self,
        key: &str,
        by: &str,
        filter: &Filter,
        limit: usize,
        offset: usize,
    ) -> rusqlite::Result<Vec<StoredGroup>> {
        // The ids of the groups of the bucket are found first, and
        // only those groups are read.
        //
        // The other way round reads every group of the result set and
        // throws away the ones that are not in the bucket: a scan of a
        // whole drive has tens of thousands of groups, and the read of
        // them all costs half a second for a bucket that holds a
        // handful.
        let ids = self.bucket_group_ids(key, by, filter)?;

        if ids.is_empty() {
            return Ok(Vec::new());
        }

        self.groups_by_ids(&ids, limit, offset)
    }

    /// The ids of the groups of one bucket.
    ///
    /// The bucket of a group is made from the path of its first copy,
    /// and the first copy is the copy whose path comes first in the
    /// alphabet. The ids are found without reading the copies
    /// themselves.
    fn bucket_group_ids(
        &self,
        key: &str,
        by: &str,
        filter: &Filter,
    ) -> rusqlite::Result<Vec<u64>> {
        // The path of the first copy of every group.
        //
        // The path is the smallest path of the group, and the smallest
        // path is the copy in the folder that comes first in the
        // alphabet. It is the same copy the name order uses, so that
        // the two orders agree.
        //
        // The bucket of a group is found in the database and not in
        // Rust. The result set of a scan of a whole drive is hundreds
        // of thousands of groups, and the path of every one of them is
        // a string that is read and thrown away just to see which
        // bucket it is in. The bucket is asked for in the query, and
        // only the groups of the one bucket come back.
        let bucket = bucket_sql(by);

        let sql = format!(
            "SELECT g.id
             FROM groups g
             WHERE g.copies >= ?1
               AND {bucket} = ?7
               AND (?2 IS NULL OR EXISTS (
                     SELECT 1 FROM members s
                     WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?2 || '%'))
               AND (?3 IS NULL OR EXISTS (
                     SELECT 1 FROM members v
                     WHERE v.group_id = g.id AND v.volume = ?3))
               AND (?4 IS NULL OR g.identical_metadata = ?4)
               AND (?5 IS NULL OR EXISTS (
                     SELECT 1 FROM members f
                     WHERE f.group_id = g.id AND f.path LIKE ?5 || '%' ESCAPE '\\'))
               AND (?6 IS NULL OR EXISTS (
                     SELECT 1 FROM members x
                     WHERE x.group_id = g.id
                       AND EXISTS (SELECT 1 FROM json_each(?6) j
                                   WHERE lower(x.path) LIKE '%.' || j.value
                                      OR (j.value = 'no extension'
                                          AND lower(x.path) NOT LIKE '%.%'))))
             ORDER BY g.first_path"
        );

        let mut statement = self.connection.prepare(&sql)?;

        let rows = statement.query_map(
            params![
                filter.min_copies as i64,
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
                key,
            ],
            |row| row.get::<_, i64>(0),
        )?;

        let mut ids = Vec::new();
        for row in rows {
            ids.push(row? as u64);
        }

        Ok(ids)
    }

    /// Reads the groups with the given ids.
    ///
    /// The groups are read a page at a time, and the order of the ids
    /// is the order of the groups.
    pub fn groups_by_ids(
        &self,
        ids: &[u64],
        limit: usize,
        offset: usize,
    ) -> rusqlite::Result<Vec<StoredGroup>> {
        let sql = "SELECT g.id, g.size, g.hash, g.identical_metadata, g.keeper_path,
                    m.path, m.volume, m.size, m.mtime, m.ino, m.dev, m.nlink,
                    m.hard_link, m.verification, m.keeper, m.mtime_ns, m.ctime, m.ctime_ns
             FROM groups g
             JOIN members m ON m.group_id = g.id
             WHERE g.id IN (SELECT value FROM json_each(?1))
             ORDER BY g.id, m.path";

        let list = serde_json::to_string(
            &ids
                .iter()
                .skip(offset)
                .take(if limit == 0 { ids.len() } else { limit })
                .map(|id| *id as i64)
                .collect::<Vec<_>>(),
        )
        .unwrap_or_else(|_| "[]".to_string());

        let mut statement = self.connection.prepare(sql)?;

        let rows = statement.query_map(params![list], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, i64>(3)?,
                row.get::<_, Option<String>>(4)?,
                row.get::<_, String>(5)?,
                row.get::<_, i64>(6)?,
                row.get::<_, i64>(7)?,
                row.get::<_, i64>(8)?,
                row.get::<_, i64>(9)?,
                row.get::<_, i64>(10)?,
                row.get::<_, i64>(11)?,
                row.get::<_, i64>(12)?,
                row.get::<_, String>(13)?,
                row.get::<_, i64>(14)?,
                row.get::<_, i64>(15)?,
                row.get::<_, i64>(16)?,
                row.get::<_, i64>(17)?,
            ))
        })?;

        // The groups are put together from the rows.
        let mut groups: Vec<StoredGroup> = Vec::new();

        for row in rows {
            let (
                id,
                size,
                hash,
                identical_metadata,
                _keeper_path,
                path,
                volume,
                member_size,
                mtime,
                ino,
                dev,
                nlink,
                hard_link,
                verification,
                keeper,
                mtime_ns,
                ctime,
                ctime_ns,
            ) = row?;

            let member = StoredMember {
                path: PathBuf::from(path),
                volume: volume as u32,
                size: member_size as u64,
                mtime,
                mtime_ns,
                ctime,
                ctime_ns,
                ino: ino as u64,
                dev: dev as u64,
                nlink: nlink as u64,
                hard_link: hard_link != 0,
                verification,
                keeper: keeper != 0,
            };

            match groups.last_mut() {
                Some(group) if group.id == id as u64 => group.members.push(member),
                _ => groups.push(StoredGroup {
                    id: id as u64,
                    size: size as u64,
                    hash,
                    identical_metadata: identical_metadata != 0,
                    members: vec![member],
                }),
            }
        }

        Ok(groups)
    }


    /// The files that are to be moved out of every bucket.
    ///
    /// The keeper of every group is left out: the keeper is the copy
    /// that stays. The files are read in one go, so that picking
    /// everything does not cost a read of the whole result set for
    /// every bucket.
    pub fn bucket_removables(
        &self,
        by: &str,
        filter: &Filter,
        include_keepers: bool,
        key: Option<&str>,
    ) -> rusqlite::Result<Vec<(u64, String, u64, u32)>> {
        // The files are read from the database and not from the groups.
        //
        // The groups of the whole result set are a copy of the database
        // in memory: a scan of a whole drive has tens of thousands of
        // groups and a hundred thousand files, and the copy is made
        // only to be thrown away. The query gives the files that are to
        // be moved and nothing else.
        // The bucket of a group is found in the database, so that the
        // groups of the other buckets are never read.
        let bucket = bucket_sql(by);

        let sql = format!(
            "SELECT g.id, g.first_path, m.path, m.size, m.volume,
                    m.keeper, g.size
             FROM groups g
             JOIN members m ON m.group_id = g.id
             WHERE g.copies >= ?1
               AND (?7 IS NULL OR {bucket} = ?7)
               AND (?2 IS NULL OR EXISTS (
                     SELECT 1 FROM members s
                     WHERE s.group_id = g.id AND lower(s.path) LIKE '%' || ?2 || '%'))
               AND (?3 IS NULL OR EXISTS (
                     SELECT 1 FROM members v
                     WHERE v.group_id = g.id AND v.volume = ?3))
               AND (?4 IS NULL OR g.identical_metadata = ?4)
               AND (?5 IS NULL OR EXISTS (
                     SELECT 1 FROM members f
                     WHERE f.group_id = g.id AND f.path LIKE ?5 || '%' ESCAPE '\\'))
               AND (?6 IS NULL OR EXISTS (
                     SELECT 1 FROM members x
                     WHERE x.group_id = g.id
                       AND EXISTS (SELECT 1 FROM json_each(?6) j
                                   WHERE lower(x.path) LIKE '%.' || j.value
                                      OR (j.value = 'no extension'
                                          AND lower(x.path) NOT LIKE '%.%'))))
             ORDER BY g.id, m.path"
        );

        let mut statement = self.connection.prepare(&sql)?;

        let rows_of_group = statement.query_map(
            params![
                filter.min_copies as i64,
                filter.search.as_deref(),
                filter.volume.map(|v| v as i64),
                filter.identical.map(|b| b as i64),
                filter.folder.as_deref(),
                extension_list(&filter.extensions),
                key,
            ],
            |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, String>(2)?,
                    row.get::<_, i64>(3)?,
                    row.get::<_, i64>(4)?,
                    row.get::<_, i64>(5)?,
                    row.get::<_, i64>(6)?,
                ))
            },
        )?;

        let mut removables = Vec::new();

        // The rows come group by group, and the rows of a group are
        // ordered by their path.
        //
        // The keeper of a group is the copy that is marked as kept, or
        // the first copy of the group when no copy is marked. The
        // marked copy can be any row of the group, so the rows of a
        // group are held until the end of the group is known.
        let mut group_id: u64 = 0;
        let mut first_path = String::new();
        // Whether the group is in the bucket that was asked for.
        let mut in_bucket = true;
        // The rows of the group that is being read.
        let mut rows: Vec<(String, i64, i64, i64)> = Vec::new();

        for row in rows_of_group {
            let (id, group_first, path, size, volume, is_keeper, size_of_group) = row?;

            if id as u64 != group_id {
                // The group before is written down, and a new group
                // begins.
                if group_id != 0 {
                    write_group(
                        &mut removables,
                        group_id,
                        &first_path,
                        &rows,
                        include_keepers,
                    );
                }

                group_id = id as u64;
                first_path = group_first;
                rows.clear();

                // Only the one bucket is picked when a key is given.
                //
                // The query has already done this, and the check here
                // is a second one. The files that are here are the ones
                // that are moved to the Trash, and a file that is not in
                // the bucket the user opened must not be moved: the
                // check is cheap and it is worth it.
                in_bucket = key.is_none()
                    || bucket_key_of(Path::new(&first_path), size_of_group as u64, by)
                        == key.unwrap_or_default();
            }

            if in_bucket {
                rows.push((path, size, volume, is_keeper));
            }
        }

        // The last group.
        if group_id != 0 {
            write_group(
                &mut removables,
                group_id,
                &first_path,
                &rows,
                include_keepers,
            );
        }

        Ok(removables)
    }




    /// Marks a file as the keeper of its group.
    ///
    /// A keeper that was chosen by hand is remembered as such, so that
    /// a rule that is applied later does not take it away. A rule is a
    /// default; a choice by the user is not.
    pub fn set_keeper(&self, group: u64, path: &Path) -> rusqlite::Result<()> {
        self.connection.execute(
            "UPDATE members
             SET keeper = CASE WHEN path = ?2 THEN 1 ELSE 0 END,
                 keeper_manual = CASE WHEN path = ?2 THEN 1 ELSE keeper_manual END
             WHERE group_id = ?1",
            params![group as i64, path_to_text(path)],
        )?;
        Ok(())
    }

    /// Marks the keeper of every group by a rule.
    ///
    /// The rule is applied to the members of each group, and the one
    /// that wins is marked. The groups the user has chosen a keeper for
    /// by hand are left alone: a rule is a default, not an order.
    ///
    /// The rule is one of `shortest_path`, `longest_path`, `newest`,
    /// `oldest`, `first_volume` and `last_volume`.
    pub fn apply_keeper_rule(&self, rule: &str) -> rusqlite::Result<usize> {
        let mut groups = self.connection.prepare(
            "SELECT g.id FROM groups g
             WHERE NOT EXISTS (SELECT 1 FROM members k
                               WHERE k.group_id = g.id AND k.keeper_manual = 1)",
        )?;

        let ids: Vec<u64> = groups
            .query_map([], |row| Ok(row.get::<_, i64>(0)? as u64))?
            .collect::<rusqlite::Result<Vec<_>>>()?;

        let mut changed = 0;

        for id in ids {
            let members = self.members_of(id)?;
            if members.len() < 2 {
                continue;
            }

            let Some(winner) = choose_keeper(&members, rule) else {
                continue;
            };

            // The keeper of every member of the group is cleared first,
            // so that a group that had a keeper from an earlier rule
            // does not end up with two.
            self.connection.execute(
                "UPDATE members SET keeper = 0 WHERE group_id = ?1",
                params![id as i64],
            )?;

            let updated = self.connection.execute(
                "UPDATE members SET keeper = CASE WHEN path = ?2 THEN 1 ELSE 0 END
                 WHERE group_id = ?1",
                params![id as i64, path_to_text(&winner)],
            )?;

            if updated > 0 {
                changed += 1;
            }
        }

        Ok(changed)
    }

    /// The members of a group.
    fn members_of(&self, group: u64) -> rusqlite::Result<Vec<StoredMember>> {
        let mut statement = self.connection.prepare(
            "SELECT path, volume, size, mtime, ino, dev, nlink, hard_link, verification, keeper,
                    mtime_ns, ctime, ctime_ns
             FROM members WHERE group_id = ?1 ORDER BY path",
        )?;

        let rows = statement.query_map(params![group as i64], |row| {
            Ok(StoredMember {
                path: text_to_path(&row.get::<_, String>(0)?),
                volume: row.get::<_, i64>(1)? as u32,
                size: row.get::<_, i64>(2)? as u64,
                mtime: row.get::<_, i64>(3)?,
                ino: row.get::<_, i64>(4)? as u64,
                dev: row.get::<_, i64>(5)? as u64,
                nlink: row.get::<_, i64>(6)? as u64,
                hard_link: row.get::<_, i64>(7)? != 0,
                verification: row.get::<_, String>(8)?,
                keeper: row.get::<_, i64>(9)? != 0,
                mtime_ns: row.get::<_, i64>(10)?,
                ctime: row.get::<_, i64>(11)?,
                ctime_ns: row.get::<_, i64>(12)?,
            })
        })?;

        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// The metadata the scan saw of one file.
    ///
    /// The metadata is what the scan found, and not what the file looks
    /// like now. The check before a move compares the file with it, and a
    /// file that was changed since the scan is caught by that
    /// comparison.
    pub fn member_meta(&self, path: &Path) -> Option<crate::metadata::FileMeta> {
        let mut statement = self
            .connection
            .prepare(
                "SELECT volume, size, mtime, mtime_ns, ctime, ctime_ns, ino, dev, nlink
                 FROM members WHERE path = ?1 LIMIT 1",
            )
            .ok()?;

        let row = statement
            .query_row(params![path_to_text(path)], |row| {
                Ok((
                    row.get::<_, i64>(0)?,
                    row.get::<_, i64>(1)?,
                    row.get::<_, i64>(2)?,
                    row.get::<_, i64>(3)?,
                    row.get::<_, i64>(4)?,
                    row.get::<_, i64>(5)?,
                    row.get::<_, i64>(6)?,
                    row.get::<_, i64>(7)?,
                    row.get::<_, i64>(8)?,
                ))
            })
            .ok()?;

        Some(crate::metadata::FileMeta {
            dev: row.7 as u64,
            ino: row.6 as u64,
            size: row.1 as u64,
            nlink: row.8 as u64,
            blocks: 0,
            mode: 0,
            flags: 0,
            uid: 0,
            gid: 0,
            mtime: row.2,
            mtime_ns: row.3,
            ctime: row.4,
            ctime_ns: row.5,
            birthtime: None,
        })
    }

    /// The hash of the group a file belongs to, and whether the scan
    /// compared the bytes.
    ///
    /// The hash is the hash of the whole of the files of the group, and
    /// it is the answer of a scan that read the content. It is what a
    /// file is compared against before it is moved, and the comparison
    /// is a comparison of hashes and not of bytes.
    ///
    /// The second part of the answer says whether the scan really
    /// compared the content. A quick scan put the files together by
    /// their name and their size, and the hash of such a group is
    /// nothing at all. A file of such a group cannot be compared by
    /// its hash, and the caller has to read the bytes.
    pub fn member_hash(&self, path: &Path) -> Option<(crate::hashing::ContentHash, bool)> {
        let mut statement = self
            .connection
            .prepare(
                "SELECT g.hash, m.verification FROM groups g
                 JOIN members m ON m.group_id = g.id
                 WHERE m.path = ?1 LIMIT 1",
            )
            .ok()?;

        let (hex, verification): (String, String) = statement
            .query_row(params![path_to_text(path)], |row| Ok((row.get(0)?, row.get(1)?)))
            .ok()?;

        Some((
            crate::hashing::ContentHash(hex_to_bytes(&hex)?),
            verification == "Verified",
        ))
    }

    /// The keeper of each group.
    pub fn keepers(&self) -> rusqlite::Result<Vec<(u64, PathBuf)>> {
        let mut statement = self
            .connection
            .prepare("SELECT group_id, path FROM members WHERE keeper = 1")?;
        let rows = statement.query_map([], |row| {
            Ok((row.get::<_, i64>(0)? as u64, row.get::<_, String>(1)?))
        })?;

        let mut out = Vec::new();
        for row in rows {
            let (group, path) = row?;
            out.push((group, text_to_path(&path)));
        }
        Ok(out)
    }
}

/// Writes the groups of a scan into the store, one at a time.
///
/// The groups are written as they are found. A scan of a whole drive
/// finds hundreds of thousands of them, and holding all of them in the
/// memory of the process while they are written costs more than the
/// walk of the disk did.
///
/// The write is one transaction: a crash halfway through leaves the
/// previous results, not half of the new ones.
pub struct GroupWriter<'a> {
    transaction: rusqlite::Transaction<'a>,
    insert_group: rusqlite::CachedStatement<'a>,
    insert_member: rusqlite::CachedStatement<'a>,
}

impl<'a> GroupWriter<'a> {
    /// Writes one group.
    pub fn write(&mut self, group: &DuplicateGroup) -> rusqlite::Result<()> {
        // The path of the first copy of the group and the number of the
        // copies are written down here, and not worked out by every
        // query that needs them.
        //
        // The first copy is the smallest path of the group, and the
        // smallest path is the copy in the folder that comes first in
        // the alphabet. It is the same copy the name order uses, so
        // that the two orders agree.
        //
        // The copies are the different files of the group. Two names
        // for the same file are one copy, and a hard link is the same
        // file on two names.
        let first_path = group
            .members
            .iter()
            .map(|member| path_to_text(&member.path))
            .min()
            .unwrap_or_default();

        let mut identities: Vec<(u64, u64)> = group
            .members
            .iter()
            .map(|member| (member.meta.ino, member.meta.dev))
            .collect();
        identities.sort_unstable();
        identities.dedup();

        self.insert_group.execute(params![
            group.id as i64,
            group.size as i64,
            group.hash.hex(),
            matches!(group.kind, crate::duplicate::GroupKind::Identical) as i64,
            first_path,
            identities.len() as i64,
        ])?;

        for member in &group.members {
            self.insert_member.execute(params![
                group.id as i64,
                path_to_text(&member.path),
                member.volume as i64,
                member.meta.size as i64,
                member.meta.mtime,
                member.meta.ino as i64,
                member.meta.dev as i64,
                member.meta.nlink as i64,
                member.hard_link as i64,
                format!("{:?}", member.verification),
                member.meta.mtime_ns,
                member.meta.ctime,
                member.meta.ctime_ns,
            ])?;
        }

        Ok(())
    }

    /// Finishes the write.
    pub fn commit(self) -> rusqlite::Result<()> {
        self.transaction.commit()
    }
}

/// What the results are asked for.
///
/// The query is the whole of what the interface can change about the
/// results: what is searched for, which drive is shown, how the groups
/// are sorted and how many copies a group must have to be shown.
#[derive(Debug, Clone, Default)]
pub struct GroupQuery {
    /// The number of groups to return.
    pub limit: u32,
    /// The number of groups to skip.
    pub offset: u32,
    /// A search over the paths.
    pub search: Option<String>,
    /// A filter over the volume.
    pub volume: Option<u32>,
    /// A filter over the kind of group.
    pub kind: Option<String>,
    /// A filter over the folder the copies are in.
    ///
    /// A group is shown when at least one of its copies is in the
    /// folder. The filter is in the core, and not in the app, so that
    /// the pages hold groups and not the groups that happen to be on
    /// the page.
    pub folder: Option<String>,
    /// The order the groups are in.
    pub sort: String,
    /// Whether the order is the other way round.
    ///
    /// The order the groups are in is the one that shows the most
    /// interesting groups first. The user sometimes wants the other
    /// way round, to see the small ones first.
    pub descending: bool,
    /// The extensions the files must have.
    ///
    /// A group is shown when at least one of its copies has one of the
    /// extensions.
    pub extensions: Vec<String>,
    /// The smallest number of copies a group must have to be shown.
    pub min_copies: u32,
}

/// What the buckets are asked for.
///
/// A bucket is a set of groups that belong together. The query says
/// what they are grouped by and how many buckets are returned.
#[derive(Debug, Clone, Default)]
pub struct BucketQuery {
    /// The number of buckets to return.
    pub limit: u32,
    /// The number of buckets to skip.
    pub offset: u32,
    /// A search over the paths.
    pub search: Option<String>,
    /// A filter over the volume.
    pub volume: Option<u32>,
    /// A filter over the kind of group.
    pub kind: Option<String>,
    /// A filter over the folder the copies are in.
    pub folder: Option<String>,
    /// What the groups are grouped by: `folder` or `name`.
    pub by: String,
    /// The order the buckets are in.
    ///
    /// The buckets are ordered by the space that can be freed by
    /// default, because that is the order the user gets the most out
    /// of.
    pub sort: String,
    /// Whether the order is the other way round.
    pub descending: bool,
    /// The extensions the files must have.
    pub extensions: Vec<String>,
    /// The smallest number of copies a group must have to be shown.
    pub min_copies: u32,
}

/// Chooses the keeper of a group by a rule.
///
/// The rule is applied to the members of the group. A hard link of
/// another member is never the keeper: it is the same file under another
/// name, and moving it would take the keeper's data with it.
fn choose_keeper(members: &[StoredMember], rule: &str) -> Option<PathBuf> {
    // A hard link is the same file as another member. Keeping it would
    // not keep a separate copy, and moving it would empty the file that
    // is kept.
    let candidates: Vec<&StoredMember> = members.iter().filter(|m| !m.hard_link).collect();
    let candidates = if candidates.is_empty() {
        members.iter().collect()
    } else {
        candidates
    };

    match rule {
        // The shortest path is the one that is easiest to find again: it
        // is the one with the fewest folders in it.
        "shortest_path" => candidates
            .iter()
            .min_by_key(|m| m.path.components().count())
            .map(|m| m.path.clone()),
        "longest_path" => candidates
            .iter()
            .max_by_key(|m| m.path.components().count())
            .map(|m| m.path.clone()),
        // The newest copy is the one the user is most likely to be using.
        "newest" => candidates
            .iter()
            .max_by_key(|m| m.mtime)
            .map(|m| m.path.clone()),
        "oldest" => candidates
            .iter()
            .min_by_key(|m| m.mtime)
            .map(|m| m.path.clone()),
        // The first or the last volume, so that the copy that is kept is
        // on a disk the user names.
        "first_volume" => candidates
            .iter()
            .min_by_key(|m| (m.volume, &m.path))
            .map(|m| m.path.clone()),
        "last_volume" => candidates
            .iter()
            .max_by_key(|m| (m.volume, &m.path))
            .map(|m| m.path.clone()),
        // The name is the last rule, so that the choice is the same on
        // every run.
        _ => candidates
            .iter()
            .min_by(|a, b| a.path.cmp(&b.path))
            .map(|m| m.path.clone()),
    }
}

/// The filter of a group query.
/// The filter the groups are read through.
///
/// The filter is applied in SQL, so that a file that is not wanted is
/// never read at all.
pub struct Filter {
    /// A search over the paths.
    pub search: Option<String>,
    /// A filter over the volume.
    pub volume: Option<u32>,
    /// A filter over the kind of the group.
    pub identical: Option<bool>,
    /// A filter over the folder the copies are in.
    pub folder: Option<String>,
    /// The smallest number of copies a group must have.
    pub min_copies: u32,
    /// The extensions the files must have.
    ///
    /// A group is shown when at least one of its copies has one of the
    /// extensions. The filter is in the core, and not in the app, so
    /// that a page holds the groups that match and not the groups that
    /// happen to be on the page.
    pub extensions: Vec<String>,
}

/// A record of a file that was moved to the Trash.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Operation {
    /// The id of the operation.
    pub id: i64,
    /// The batch the operation belongs to.
    pub batch: String,
    /// Where the file was.
    pub original_path: PathBuf,
    /// The UUID of the volume it was on.
    pub volume_uuid: Option<String>,
    /// The filesystem id of the volume.
    pub volume_fsid: u64,
    /// The device the file was on.
    pub dev: u64,
    /// The inode of the file.
    pub ino: u64,
    /// The size of the file.
    pub size: u64,
    /// The content hash of the file.
    pub hash: Option<String>,
    /// The keeper of the group the file belonged to.
    pub keeper_path: Option<PathBuf>,
    /// Where the file went.
    pub trash_path: Option<PathBuf>,
    /// The state of the operation.
    pub state: String,
    /// Why it failed, when it failed.
    pub failure: Option<String>,
    /// When the operation was recorded.
    pub created_at: i64,
    /// When the operation finished.
    pub finished_at: Option<i64>,
}

/// The state of a recorded operation.
pub const STATE_INTENT: &str = "intent";
pub const STATE_DONE: &str = "done";
pub const STATE_FAILED: &str = "failed";
/// The state of a move that was put back.
pub const STATE_RESTORED: &str = "restored";

impl Store {
    /// Records the intention to move a file.
    ///
    /// This is written before the move, so that a crash between the write
    /// and the move leaves a record of what was about to happen.
    pub fn record_intent(
        &self,
        batch: &str,
        path: &Path,
        volume: Option<&VolumeIdentity>,
        meta: &FileMeta,
        hash: Option<&str>,
        keeper: Option<&Path>,
    ) -> rusqlite::Result<i64> {
        self.connection.execute(
            "INSERT INTO operations(batch_id, original_path, volume_uuid, volume_fsid, dev, ino,
                                   size, hash, keeper_path, state, created_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
            params![
                batch,
                path_to_text(path),
                volume.and_then(|v| v.uuid.as_deref()),
                volume.map(|v| v.device).unwrap_or(0) as i64,
                meta.dev as i64,
                meta.ino as i64,
                meta.size as i64,
                hash,
                keeper.map(path_to_text),
                STATE_INTENT,
                now()
            ],
        )?;
        Ok(self.connection.last_insert_rowid())
    }

    /// Records that a file was moved.
    ///
    /// A file that is in the Trash is not in the result set any more, so
    /// it is forgotten. A group that is left with a single file is not a
    /// group of duplicates, and it goes as well.
    pub fn record_done(
        &self,
        id: i64,
        trash_path: &Path,
        state: Option<&str>,
    ) -> rusqlite::Result<()> {
        self.connection.execute(
            "UPDATE operations SET state = ?2, trash_path = ?3, finished_at = ?4 WHERE id = ?1",
            params![
                id,
                state.unwrap_or(STATE_DONE),
                path_to_text(trash_path),
                now()
            ],
        )?;

        // The path that was moved is the one the operation holds.
        let moved: Option<String> = self
            .connection
            .query_row(
                "SELECT original_path FROM operations WHERE id = ?1",
                params![id],
                |row| row.get(0),
            )
            .ok();

        if let Some(moved) = moved {
            self.forget(&PathBuf::from(moved))?;
        }

        Ok(())
    }

    /// Removes a file from the result set.
    ///
    /// A group needs two files to be a group of duplicates. The group of
    /// a file that has gone is left with fewer, and goes as well.
    ///
    /// Only the group of the file that went is looked at. The whole of
    /// the table of the members was walked to find the groups that are
    /// left with too few files, and the walk took a tenth of a second
    /// every time a file was moved: a move of ten thousand files walked
    /// a few hundred thousand rows ten thousand times.
    pub fn forget(&self, path: &Path) -> rusqlite::Result<()> {
        let text = path_to_text(path);

        // The group of the file is found before the file goes, because
        // afterwards there is nothing left to find it by.
        let group: Option<i64> = self
            .connection
            .query_row(
                "SELECT group_id FROM members WHERE path = ?1 LIMIT 1",
                params![text],
                |row| row.get(0),
            )
            .ok();

        self.connection
            .execute("DELETE FROM members WHERE path = ?1", params![text])?;

        if let Some(group) = group {
            self.connection.execute(
                "DELETE FROM groups
                 WHERE id = ?1
                   AND (SELECT COUNT(*) FROM members WHERE group_id = ?1) < 2",
                params![group],
            )?;
        }

        Ok(())
    }

    /// Records that a move failed.
    pub fn record_failed(&self, id: i64, failure: &str) -> rusqlite::Result<()> {
        self.connection.execute(
            "UPDATE operations SET state = ?2, failure = ?3, finished_at = ?4 WHERE id = ?1",
            params![id, STATE_FAILED, failure, now()],
        )?;
        Ok(())
    }

    /// Keeps the log from growing without end.
    ///
    /// The log holds what the user did, and the user can look at it for
    /// a long time. Only the newest rows are kept: the older ones are
    /// not what the user is looking for, and they cost space that the
    /// app does not need.
    ///
    /// The rows that were put back are kept for longer than the rest,
    /// because a file that was put back can still be put back again.
    pub fn trim_operations(&self, keep: u32) -> rusqlite::Result<()> {
        self.connection.execute(
            "DELETE FROM operations
             WHERE id NOT IN (
                 SELECT id FROM operations ORDER BY id DESC LIMIT ?1
             )
             AND id NOT IN (
                 SELECT id FROM operations WHERE state = ?2 ORDER BY id DESC LIMIT ?3
             )",
            params![keep as i64, STATE_RESTORED, keep as i64],
        )?;
        Ok(())
    }

    /// Gives the space of the deleted rows back to the system.
    ///
    /// SQLite keeps the pages of a deleted row until the file is
    /// packed. A scan that found many duplicates and then deleted them
    /// leaves the file the size it was, and the space is only given
    /// back when this is called.
    ///
    /// The write-ahead log is checkpointed as well. The store writes in
    /// that mode, and the packed pages sit in the log until the log is
    /// written into the file. Without the checkpoint the file on the
    /// disk stays the size it was.
    ///
    /// The packing is only done when the space that is free is worth
    /// it. Packing rewrites the whole file, and a store of a big disk
    /// is slow to write, so a file that is mostly full is left alone.
    pub fn compact(&self) -> rusqlite::Result<()> {
        let (pages, free): (i64, i64) = self.connection.query_row(
            "SELECT (SELECT page_count FROM pragma_page_count),
                    (SELECT freelist_count FROM pragma_freelist_count)",
            [],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;

        // A quarter of the file has to be free, and there have to be
        // enough pages for it to be worth the writing.
        if free < pages / 4 || free < 64 {
            return Ok(());
        }

        self.connection.execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    /// The operations of a batch.
    pub fn operations(&self, batch: Option<&str>, limit: u32) -> rusqlite::Result<Vec<Operation>> {
        let mut statement = self.connection.prepare(
            "SELECT id, batch_id, original_path, volume_uuid, volume_fsid, dev, ino, size,
                    hash, keeper_path, trash_path, state, failure, created_at, finished_at
             FROM operations
             WHERE ?1 IS NULL OR batch_id = ?1
             ORDER BY id DESC
             LIMIT ?2",
        )?;

        let rows = statement.query_map(params![batch, limit as i64], |row| {
            Ok(Operation {
                id: row.get(0)?,
                batch: row.get(1)?,
                original_path: text_to_path(&row.get::<_, String>(2)?),
                volume_uuid: row.get(3)?,
                volume_fsid: row.get::<_, i64>(4)? as u64,
                dev: row.get::<_, i64>(5)? as u64,
                ino: row.get::<_, i64>(6)? as u64,
                size: row.get::<_, i64>(7)? as u64,
                hash: row.get(8)?,
                keeper_path: row.get::<_, Option<String>>(9)?.map(|p| text_to_path(&p)),
                trash_path: row.get::<_, Option<String>>(10)?.map(|p| text_to_path(&p)),
                state: row.get(11)?,
                failure: row.get(12)?,
                created_at: row.get(13)?,
                finished_at: row.get(14)?,
            })
        })?;

        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// The batches that have been recorded.
    pub fn batches(&self, limit: u32) -> rusqlite::Result<Vec<(String, i64, i64)>> {
        let mut statement = self.connection.prepare(
            "SELECT batch_id, COUNT(*), COALESCE(SUM(size), 0) FROM operations
             GROUP BY batch_id ORDER BY MAX(id) DESC LIMIT ?1",
        )?;
        let rows = statement.query_map(params![limit as i64], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, i64>(2)?,
            ))
        })?;

        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    /// The operations that were recorded as an intention but never
    /// finished.
    ///
    /// These are the ones a crash left behind. They are looked at when
    /// the app starts, and the user is told.
    pub fn unfinished(&self) -> rusqlite::Result<Vec<Operation>> {
        self.operations(None, 10_000).map(|ops| {
            ops.into_iter()
                .filter(|op| op.state == STATE_INTENT)
                .collect()
        })
    }

    /// One operation, by its id.
    ///
    /// The answer is `None` when there is no operation with that id.
    pub fn operation(&self, id: i64) -> rusqlite::Result<Option<Operation>> {
        let mut statement = self.connection.prepare(
            "SELECT id, batch_id, original_path, volume_uuid, volume_fsid, dev, ino, size,
                    hash, keeper_path, trash_path, state, failure, created_at, finished_at
             FROM operations
             WHERE id = ?1",
        )?;

        let mut rows = statement.query_map(params![id], |row| {
            Ok(Operation {
                id: row.get(0)?,
                batch: row.get(1)?,
                original_path: text_to_path(&row.get::<_, String>(2)?),
                volume_uuid: row.get(3)?,
                volume_fsid: row.get::<_, i64>(4)? as u64,
                dev: row.get::<_, i64>(5)? as u64,
                ino: row.get::<_, i64>(6)? as u64,
                size: row.get::<_, i64>(7)? as u64,
                hash: row.get(8)?,
                keeper_path: row.get::<_, Option<String>>(9)?.map(|p| text_to_path(&p)),
                trash_path: row.get::<_, Option<String>>(10)?.map(|p| text_to_path(&p)),
                state: row.get(11)?,
                failure: row.get(12)?,
                created_at: row.get(13)?,
                finished_at: row.get(14)?,
            })
        })?;

        match rows.next() {
            Some(row) => Ok(Some(row?)),
            None => Ok(None),
        }
    }

    /// Records that a file was put back where it was.
    ///
    /// The state is the one of a move that was undone, and the failure
    /// says so. The row stays in the log: the user can see that the
    /// file was moved and that it was put back.
    ///
    /// The place the file went to is kept, so that the move can be done
    /// again. The redo puts the file back in the Trash, and it needs to
    /// know where the file was.
    pub fn record_restored(&self, id: i64) -> rusqlite::Result<()> {
        self.connection.execute(
            "UPDATE operations
             SET state = ?2, failure = ?3, finished_at = ?4
             WHERE id = ?1",
            params![id, STATE_RESTORED, "the file was put back", now()],
        )?;
        Ok(())
    }

    /// Records that a file was put back in the Trash.
    ///
    /// This is the redo of a move that was put back. The state is the
    /// one of a move that is done, and the place the file went to is
    /// written down again.
    pub fn record_redone(&self, id: i64, trash_path: &Path) -> rusqlite::Result<()> {
        self.connection.execute(
            "UPDATE operations
             SET state = ?2, failure = NULL, trash_path = ?3, finished_at = ?4
             WHERE id = ?1",
            params![id, STATE_DONE, path_to_text(trash_path), now()],
        )?;
        Ok(())
    }
}

/// The current time, as a Unix timestamp.
fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Stores a path as text.
///
/// A path that is not valid UTF-8 is stored with the bytes that could not
/// be encoded replaced. The path is only ever used for display and for
/// the Trash, and a path that cannot be encoded is a path the user
/// cannot type either.
fn path_to_text(path: &Path) -> String {
    path.to_string_lossy().into_owned()
}

/// Reads a path back from text.
fn text_to_path(text: &str) -> PathBuf {
    PathBuf::from(text)
}

/// Reads a hash out of its hex form.
///
/// The hash is written as lower case hex, two characters per byte. A
/// string that is not of that shape is not a hash, and there is no hash
/// to read out of it.
fn hex_to_bytes(text: &str) -> Option<[u8; 32]> {
    if text.len() != 64 {
        return None;
    }

    let mut out = [0u8; 32];

    for (index, chunk) in text.as_bytes().chunks(2).enumerate() {
        let high = (chunk[0] as char).to_digit(16)? as u8;
        let low = (chunk[1] as char).to_digit(16)? as u8;
        out[index] = high << 4 | low;
    }

    Some(out)
}

/// The extensions as the list the query reads them in.
///
/// The list is a JSON array of the extensions, so that the query can
/// read them with `json_each`. The list is empty when there are no
/// extensions, and an empty list matches everything.
fn extension_list(extensions: &[String]) -> Option<String> {
    if extensions.is_empty() {
        return None;
    }

    Some(serde_json::to_string(extensions).unwrap_or_default())
}

/// The keeper of a group.
///
/// The keeper is the member the core has marked, and it is the first
/// member when the core has marked none.
/// Writes the files of one group down, without the keeper.
///
/// The keeper of a group is the copy that is marked as kept, or the
/// first copy of the group when no copy is marked. The first copy is
/// the copy whose path comes first in the alphabet.
fn write_group(
    removables: &mut Vec<(u64, String, u64, u32)>,
    group_id: u64,
    first_path: &str,
    rows: &[(String, i64, i64, i64)],
    include_keepers: bool,
) {
    let keeper = rows
        .iter()
        .find(|(_, _, _, is_keeper)| *is_keeper != 0)
        .map(|(path, _, _, _)| path.clone())
        .unwrap_or_else(|| first_path.to_string());

    for (path, size, volume, _) in rows {
        if !include_keepers && *path == keeper {
            continue;
        }
        removables.push((group_id, path.clone(), *size as u64, *volume as u32));
    }
}

/// The expression that gives the bucket of a group in SQL.
///
/// The buckets are made of the path of the first copy of the group and
/// of the size of the group. The expression is the same rule as
/// `bucket_key_of`, written in SQL so that the groups of one bucket are
/// found in the database and not by reading every path of the result
/// set.
fn bucket_sql(by: &str) -> String {
    match by {
        "name" => name_bucket_sql("g.first_path"),
        "kind" => kind_bucket_sql("g.first_path"),
        "category" => category_bucket_sql("g.first_path"),
        "size" => size_bucket_sql("g.size"),
        _ => folder_bucket_sql("g.first_path"),
    }
}

/// The folder of a path, in SQL.
///
/// The folder is the path without the name of the file at the end. The
/// name is found by looking for the last slash, and SQLite has no way
/// of looking for the last one: the path is turned round, the slash is
/// found, and the path is turned back.
fn folder_bucket_sql(path: &str) -> String {
    format!(
        "CASE WHEN instr(reverse({path}), '/') = 0
               THEN ''
               WHEN length({path}) - instr(reverse({path}), '/') = 0 THEN '/'
               ELSE substr({path}, 1, length({path}) - instr(reverse({path}), '/'))
          END"
    )
}

/// The name of a path, in SQL.
///
/// The name is what comes after the last slash.
fn name_bucket_sql(path: &str) -> String {
    format!(
        "CASE WHEN instr(reverse({path}), '/') = 0
               THEN {path}
               ELSE substr({path}, length({path}) - instr(reverse({path}), '/') + 2)
          END"
    )
}

/// The extension of a path, in SQL.
///
/// The extension is what comes after the last dot. A path that has no
/// dot has no extension, and a file that starts with a dot has no
/// extension either: the dot of ".hidden" is the start of the name and
/// not a dot in the middle of it.
fn kind_bucket_sql(path: &str) -> String {
    let name = name_bucket_sql(path);
    format!(
        "CASE
             WHEN instr(reverse({name}), '.') = 0 THEN 'no extension'
             WHEN instr(reverse({name}), '.') = length({name}) THEN 'no extension'
             ELSE lower(substr({name}, length({name}) - instr(reverse({name}), '.') + 2))
         END"
    )
}

/// The category of a path, in SQL.
///
/// The category is the kind of file the person recognises: a picture, a
/// document, an archive, a sound, a film, or source code. The list is
/// the same one the app uses, so that the two agree on what a picture
/// is.
fn category_bucket_sql(path: &str) -> String {
    let name = name_bucket_sql(path);
    let extension = format!(
        "CASE
             WHEN instr(reverse({name}), '.') = 0 THEN ''
             WHEN instr(reverse({name}), '.') = length({name}) THEN ''
             ELSE lower(substr({name}, length({name}) - instr(reverse({name}), '.') + 2))
         END"
    );

    format!(
        "CASE {extension}
             WHEN '' THEN 'other'
             WHEN 'jpg' THEN 'images'
             WHEN 'jpeg' THEN 'images'
             WHEN 'png' THEN 'images'
             WHEN 'gif' THEN 'images'
             WHEN 'heic' THEN 'images'
             WHEN 'heif' THEN 'images'
             WHEN 'tiff' THEN 'images'
             WHEN 'tif' THEN 'images'
             WHEN 'bmp' THEN 'images'
             WHEN 'webp' THEN 'images'
             WHEN 'raw' THEN 'images'
             WHEN 'dng' THEN 'images'
             WHEN 'svg' THEN 'images'
             WHEN 'psd' THEN 'images'
             WHEN 'pdf' THEN 'documents'
             WHEN 'doc' THEN 'documents'
             WHEN 'docx' THEN 'documents'
             WHEN 'rtf' THEN 'documents'
             WHEN 'txt' THEN 'documents'
             WHEN 'md' THEN 'documents'
             WHEN 'pages' THEN 'documents'
             WHEN 'odt' THEN 'documents'
             WHEN 'ppt' THEN 'documents'
             WHEN 'pptx' THEN 'documents'
             WHEN 'key' THEN 'documents'
             WHEN 'numbers' THEN 'documents'
             WHEN 'csv' THEN 'documents'
             WHEN 'xls' THEN 'documents'
             WHEN 'xlsx' THEN 'documents'
             WHEN 'zip' THEN 'archives'
             WHEN 'tar' THEN 'archives'
             WHEN 'gz' THEN 'archives'
             WHEN 'bz2' THEN 'archives'
             WHEN 'xz' THEN 'archives'
             WHEN '7z' THEN 'archives'
             WHEN 'rar' THEN 'archives'
             WHEN 'dmg' THEN 'archives'
             WHEN 'pkg' THEN 'archives'
             WHEN 'iso' THEN 'archives'
             WHEN 'mp3' THEN 'audio'
             WHEN 'm4a' THEN 'audio'
             WHEN 'aac' THEN 'audio'
             WHEN 'wav' THEN 'audio'
             WHEN 'flac' THEN 'audio'
             WHEN 'aiff' THEN 'audio'
             WHEN 'aif' THEN 'audio'
             WHEN 'ogg' THEN 'audio'
             WHEN 'alac' THEN 'audio'
             WHEN 'mp4' THEN 'video'
             WHEN 'mov' THEN 'video'
             WHEN 'm4v' THEN 'video'
             WHEN 'avi' THEN 'video'
             WHEN 'mkv' THEN 'video'
             WHEN 'wmv' THEN 'video'
             WHEN 'webm' THEN 'video'
             WHEN 'm2ts' THEN 'video'
             WHEN 'swift' THEN 'code'
             WHEN 'rs' THEN 'code'
             WHEN 'py' THEN 'code'
             WHEN 'js' THEN 'code'
             WHEN 'ts' THEN 'code'
             WHEN 'tsx' THEN 'code'
             WHEN 'jsx' THEN 'code'
             WHEN 'c' THEN 'code'
             WHEN 'h' THEN 'code'
             WHEN 'cpp' THEN 'code'
             WHEN 'go' THEN 'code'
             WHEN 'java' THEN 'code'
             WHEN 'rb' THEN 'code'
             WHEN 'sh' THEN 'code'
             WHEN 'json' THEN 'code'
             WHEN 'yaml' THEN 'code'
             WHEN 'toml' THEN 'code'
             WHEN 'html' THEN 'code'
             WHEN 'css' THEN 'code'
             ELSE 'other'
         END"
    )
}

/// The band of a size, in SQL.
fn size_bucket_sql(size: &str) -> String {
    format!(
        "CASE
             WHEN {size} < 1024 THEN '<1 KB'
             WHEN {size} < 1048576 THEN '1 KB\u{2013}1 MB'
             WHEN {size} < 1073741824 THEN '1 MB\u{2013}1 GB'
             WHEN {size} < 1099511627776 THEN '1 GB\u{2013}1 TB'
             WHEN {size} < 1125899906842624 THEN '1 TB\u{2013}1 PB'
             WHEN {size} < 1152921504606846976 THEN '1 PB\u{2013}1 EB'
             ELSE '1 EB+'
         END"
    )
}

/// The key of the bucket a file belongs to.
///
/// The key is the folder the file is in, or the name of the file. The
/// key is what the buckets are sorted and looked up by.
fn bucket_key(path: &Path, by: &str) -> String {
    if by == "name" {
        path.file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_else(|| path.to_string_lossy().into_owned())
    } else {
        path.parent()
            .map(|parent| parent.to_string_lossy().into_owned())
            .unwrap_or_else(|| "/".to_string())
    }
}

/// The label shown for a bucket whose key is known.
///
/// The key of a bucket of kinds is the extension without the dot, and
/// the key of a bucket of categories is the name of the category. The
/// label is the key with the dot in front of it, or the name of the
/// category with the first letter in upper case.
fn bucket_label_of(key: &str, by: &str) -> String {
    match by {
        "kind" => kind_label(key),
        "category" => category_label(key),
        "size" => size_band_label(key),
        _ => bucket_label(key, by),
    }
}

/// The label shown for a bucket.
///
/// A bucket of folders shows the name of the folder, not the whole
/// path: the user sees the name they know the folder by.
fn bucket_label(key: &str, by: &str) -> String {
    if by == "name" || key == "/" {
        key.to_string()
    } else {
        Path::new(key)
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_else(|| key.to_string())
    }
}



/// The bucket of a group, from the path of its first copy.
///
/// The path and the size are enough to know the bucket of a group, and
/// the bucket is made without reading the group itself. The rules are
/// the rules of `bucket_of`, and the two have to agree.
fn bucket_key_of(path: &Path, size: u64, by: &str) -> String {
    match by {
        "kind" => kind_key(path),
        "category" => category_key(path),
        "size" => size_band(size),
        _ => bucket_key(path, by),
    }
}

/// The category of a file, as a key.
///
/// The category is the kind of file the person recognises: an image, a
/// document, an archive, a sound, a film, or source code. The list is
/// the same one the app uses, so that the two agree on what a picture
/// is.
fn category_key(path: &Path) -> String {
    let extension = path
        .extension()
        .map(|extension| extension.to_string_lossy().to_lowercase())
        .unwrap_or_default();

    if extension.is_empty() {
        return "other".to_string();
    }

    let category = match extension.as_str() {
        "jpg" | "jpeg" | "png" | "gif" | "heic" | "heif" | "tiff" | "tif" | "bmp" | "webp"
        | "raw" | "dng" | "svg" | "psd" => "images",
        "pdf" | "doc" | "docx" | "rtf" | "txt" | "md" | "pages" | "odt" | "ppt" | "pptx"
        | "key" | "numbers" | "csv" | "xls" | "xlsx" => "documents",
        "zip" | "tar" | "gz" | "bz2" | "xz" | "7z" | "rar" | "dmg" | "pkg" | "iso" => "archives",
        "mp3" | "m4a" | "aac" | "wav" | "flac" | "aiff" | "aif" | "ogg" | "alac" => "audio",
        "mp4" | "mov" | "m4v" | "avi" | "mkv" | "wmv" | "webm" | "m2ts" => "video",
        "swift" | "rs" | "py" | "js" | "ts" | "tsx" | "jsx" | "c" | "h" | "cpp" | "go" | "java"
        | "rb" | "sh" | "json" | "yaml" | "toml" | "html" | "css" => "code",
        _ => "other",
    };

    category.to_string()
}

/// The label shown for a category.
fn category_label(key: &str) -> String {
    match key {
        "images" => "Images",
        "documents" => "Documents",
        "archives" => "Archives",
        "audio" => "Audio",
        "video" => "Video",
        "code" => "Code",
        _ => "Other",
    }
    .to_string()
}

/// The kind of a file, as a key.
///
/// The kind is the extension of the file. A file without an extension
/// is in the kind of the files without one.
fn kind_key(path: &Path) -> String {
    path.extension()
        .map(|extension| extension.to_string_lossy().to_lowercase())
        .filter(|extension| !extension.is_empty())
        .unwrap_or_else(|| "no extension".to_string())
}

/// The label shown for a kind.
///
/// The extension is shown the way the user writes it, with a dot in
/// front of it.
fn kind_label(key: &str) -> String {
    if key == "no extension" {
        key.to_string()
    } else {
        format!(".{key}")
    }
}

/// The band of size a file is in, as a key.
///
/// The bands are powers of two, so that the bands are the same on
/// every machine and the same on every scan.
fn size_band(size: u64) -> String {
    match size {
        s if s < 1 << 10 => "<1 KB",
        s if s < 1 << 20 => "1 KB–1 MB",
        s if s < 1 << 30 => "1 MB–1 GB",
        s if s < 1 << 40 => "1 GB–1 TB",
        s if s < 1 << 50 => "1 TB–1 PB",
        s if s < 1 << 60 => "1 PB–1 EB",
        _ => "1 EB+",
    }
    .to_string()
}

/// The label shown for a band of size.
fn size_band_label(key: &str) -> String {
    key.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::duplicate::{GroupKind, GroupMember, Verification};
    use crate::hashing::ContentHash;
    use crate::volume::identity_of;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-store-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn member(path: &Path, volume: u32) -> GroupMember {
        let meta = std::fs::metadata(path).unwrap();
        GroupMember {
            path: path.to_path_buf(),
            meta: FileMeta::read(&meta),
            volume,
            verification: Verification::Verified,
            hard_link: false,
            same_metadata: false,
        }
    }

    #[test]
    fn the_store_keeps_the_times_of_the_scan() {
        // The check before a move compares the file with what the scan
        // saw. The store holds the times of the scan, because the scan's
        // groups are not kept in the memory of the process any more.
        //
        // A store that lost the nanoseconds would compare a file with a
        // half-known time, and a file that was replaced in between two
        // scans would go unnoticed.
        let dir = temp_dir("times");
        let a = dir.join("a");
        std::fs::write(&a, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let meta = store.member_meta(&a).expect("the file is in the store");

        let on_disk = FileMeta::read(&std::fs::metadata(&a).unwrap());

        assert_eq!(meta.size, on_disk.size);
        assert_eq!(meta.mtime, on_disk.mtime);
        assert_eq!(meta.mtime_ns, on_disk.mtime_ns);
        assert_eq!(meta.ctime, on_disk.ctime);
        assert_eq!(meta.ctime_ns, on_disk.ctime_ns);
        assert_eq!(meta.ino, on_disk.ino);
        assert_eq!(meta.dev, on_disk.dev);

        // A file that was not scanned is not in the store.
        assert!(store.member_meta(&dir.join("nothing")).is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A reader can read the store while a writer is writing it.
    ///
    /// The scan writes its results on a thread of its own, and the
    /// window reads the results while the scan is still going. The
    /// write of the scan must not hold up the read of the window, or
    /// the window is frozen from the first second of the scan to the
    /// last.
    #[test]
    fn a_reader_can_read_the_store_while_a_writer_is_writing_it() {
        let dir = temp_dir("second-connection");
        let path = dir.join("sift.db");

        let store = open(&path).unwrap();

        let a = dir.join("a");
        std::fs::write(&a, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        // The writer holds the write of the file for as long as it
        // writes.
        let mut writer = store.group_writer().unwrap();
        writer.write(&group).unwrap();

        // The reader is a connection of its own, and it reads while the
        // writer is still going. The read comes back at once and does
        // not wait for the write to be over: the rows of the write are
        // not in the file yet, and the reader does not see them.
        let reader = store.open_second().expect("a second connection");

        let read = reader
            .query_groups(&GroupQuery {
                limit: 10,
                ..Default::default()
            })
            .expect("the reader read the store while the writer was writing");
        assert_eq!(read.total, 0, "the reader saw a write that was not done");

        // The write is finished and the reader sees it.
        writer.commit().unwrap();

        let read = reader
            .query_groups(&GroupQuery {
                limit: 10,
                ..Default::default()
            })
            .expect("the reader read the store");
        assert_eq!(read.total, 1, "the reader did not see the group");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A store in the memory of the process has no second connection.
    ///
    /// There is no file to open a second connection to, and the store
    /// says so rather than pretending that there is one.
    #[test]
    fn a_store_in_the_memory_has_no_second_connection() {
        let store = open_in_memory().unwrap();
        assert!(store.open_second().is_err());
    }

    /// The hash of the group of a file is held in the store.
    ///
    /// The hash is what a file is compared against before it is moved,
    /// and the comparison is a comparison of hashes and not of bytes.
    /// A file that was not scanned has no hash.
    #[test]
    fn the_store_keeps_the_hash_of_the_group_of_a_file() {        let dir = temp_dir("hash");
        let a = dir.join("a");
        std::fs::write(&a, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let (hash, verified) = store.member_hash(&a).expect("the file is in the store");

        assert_eq!(hash, ContentHash([7; 32]));
        assert!(verified, "the scan compared the bytes of this file");

        assert!(store.member_hash(&dir.join("nothing")).is_none());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A group of a quick scan has no hash to compare with.
    ///
    /// The quick scan puts the files together by their name and their
    /// size, and reads nothing. The hash of such a group is nothing at
    /// all, and the store says so, so that the file is compared by its
    /// bytes and not by a hash that is not there.
    #[test]
    fn a_group_of_a_quick_scan_has_no_hash() {
        let dir = temp_dir("hash-pending");
        let a = dir.join("a");
        std::fs::write(&a, b"hello").unwrap();

        let mut suspect = member(&a, 0);
        suspect.verification = Verification::Pending;

        let group = DuplicateGroup {
            id: 1,
            members: vec![suspect],
            size: 5,
            hash: ContentHash([0; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let (_, verified) = store.member_hash(&a).expect("the file is in the store");

        assert!(
            !verified,
            "a group of a quick scan has no hash to compare the file with"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_keeper_of_a_group_is_left_out_of_the_removables() {
        // The files that are to be moved are the ones of every group
        // except the keeper of the group. The keeper is the copy that
        // is marked as kept, or the first copy of the group when no copy
        // is marked.
        //
        // The files that are moved go to the Trash, so a mistake here
        // destroys a file that was to be kept.
        let dir = temp_dir("removables");
        let a = dir.join("a");
        let b = dir.join("b");
        let c = dir.join("c");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0), member(&c, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 2,
            extensions: Vec::new(),
        };

        let removables = store
            .bucket_removables("folder", &filter, false, None)
            .unwrap();

        // The keeper is the first copy, and the other two are to be
        // moved.
        assert_eq!(removables.len(), 2);
        assert!(removables.iter().all(|(id, _, _, _)| *id == 1));

        // The keeper is not among them.
        let keeper = store
            .bucket_groups(&dir.to_string_lossy(), "folder", &filter, 0, 0)
            .unwrap()
            .first()
            .and_then(|group| group.members.first())
            .map(|member| member.path.to_string_lossy().into_owned());
        if let Some(keeper) = keeper {
            assert!(
                !removables.iter().any(|(_, path, _, _)| path == &keeper),
                "the keeper was marked for removal: {keeper}"
            );
        }

        // The keepers can be asked for as well.
        let with_keepers = store
            .bucket_removables("folder", &filter, true, None)
            .unwrap();
        assert_eq!(with_keepers.len(), 3);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_of_a_bucket_are_read_a_page_at_a_time() {
        // The groups of a bucket are read one page at a time.
        //
        // A bucket can hold tens of thousands of groups, and reading
        // them all at once costs a read of the whole result set for
        // every page of the list.
        let dir = temp_dir("bucket-page");

        // Twenty groups of two copies, all in the same folder, so that
        // they are all in the same bucket.
        let mut groups = Vec::new();
        for index in 0..20 {
            let a = dir.join(format!("a{index}"));
            let b = dir.join(format!("b{index}"));
            std::fs::write(&a, b"hello").unwrap();
            std::fs::write(&b, b"hello").unwrap();

            groups.push(DuplicateGroup {
                id: index as u64 + 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 2,
            extensions: Vec::new(),
        };

        let key = dir.to_string_lossy().into_owned();

        // The first page holds ten groups, and not the twenty of the
        // bucket.
        let first = store
            .bucket_groups(&key, "folder", &filter, 10, 0)
            .unwrap();
        assert_eq!(first.len(), 10);

        // The second page holds the other ten.
        let second = store
            .bucket_groups(&key, "folder", &filter, 10, 10)
            .unwrap();
        assert_eq!(second.len(), 10);

        // The two pages do not hold the same groups.
        let first_ids: Vec<u64> = first.iter().map(|group| group.id).collect();
        let second_ids: Vec<u64> = second.iter().map(|group| group.id).collect();
        for id in &first_ids {
            assert!(!second_ids.contains(id), "the group {id} is on both pages");
        }

        // Without a limit the whole bucket comes.
        let all = store
            .bucket_groups(&key, "folder", &filter, 0, 0)
            .unwrap();
        assert_eq!(all.len(), 20);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_removables_leave_out_the_keeper_that_was_marked() {
        // The keeper that was marked is the one that stays, and the
        // other copies are the ones that are to be moved.
        let dir = temp_dir("removables-keeper");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 2,
            extensions: Vec::new(),
        };

        // The keeper is marked by hand: it is the second copy.
        store
            .connection
            .execute(
                "UPDATE members SET keeper = CASE WHEN path = ?1 THEN 1 ELSE 0 END",
                params![b.to_string_lossy().as_ref()],
            )
            .unwrap();

        let removables = store
            .bucket_removables("folder", &filter, false, None)
            .unwrap();

        assert_eq!(removables.len(), 1);
        assert_eq!(
            removables[0].1,
            a.to_string_lossy().into_owned(),
            "the marked keeper was marked for removal"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_removables_of_a_bucket_leave_out_the_keeper() {
        // The same check as the one above, but with the grouping the
        // app asks for: the group is put in a bucket by the name of
        // the file.
        let dir = temp_dir("removables-bucket");
        let a = dir.join("one/report.pdf");
        let b = dir.join("two/report.pdf");
        std::fs::create_dir_all(a.parent().unwrap()).unwrap();
        std::fs::create_dir_all(b.parent().unwrap()).unwrap();
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        store
            .connection
            .execute(
                "UPDATE members SET keeper = CASE WHEN path = ?1 THEN 1 ELSE 0 END",
                params![b.to_string_lossy().as_ref()],
            )
            .unwrap();

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 2,
            extensions: Vec::new(),
        };

        let removables = store
            .bucket_removables("name", &filter, false, None)
            .unwrap();

        assert_eq!(removables.len(), 1);
        assert_eq!(removables[0].1, a.to_string_lossy().into_owned());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_removables_leave_out_the_keeper_the_rule_picked() {
        // The rule that keeps the newest copy is applied, and the
        // removables leave the newest copy out.
        let dir = temp_dir("removables-rule");
        let a = dir.join("one/report.pdf");
        let b = dir.join("two/report.pdf");
        std::fs::create_dir_all(a.parent().unwrap()).unwrap();
        std::fs::create_dir_all(b.parent().unwrap()).unwrap();
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        // The rule picks the newest copy.
        let changed = store.apply_keeper_rule("newest").unwrap();
        assert_eq!(changed, 1);

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 2,
            extensions: Vec::new(),
        };

        let removables = store
            .bucket_removables("folder", &filter, false, None)
            .unwrap();

        assert_eq!(removables.len(), 1, "the keeper was not left out");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_sql_and_the_rust_agree_on_the_bucket_of_a_group() {
        // The bucket of a group is found in SQL when the list of the
        // buckets is made, and in Rust when the files that are to be
        // moved are found. The two have to be the same bucket, or a
        // file is moved that the window did not show.
        //
        // Every kind of bucket is checked, and the paths that are hard
        // for SQL are in the list: a path with no folder, a path with
        // no extension, a path with a dot in the folder, a path with
        // more than one dot.
        let paths = [
            "/a/b/one.txt",
            "/a/b/two.txt",
            "/a/b/three.tar.gz",
            "/a/b/no_extension",
            "/a.b/c/four.txt",
            "/root.txt",
            "/a/b/.hidden",
            "/a/b/dir.with.dots/file",
        ];

        let store = open_in_memory().unwrap();
        let connection = &store.connection;

        for path in paths {
            let size = 1024u64;

            let sql_key: String = connection
                .query_row(
                    &format!("SELECT {}", folder_bucket_sql("?1")),
                    params![path],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(
                sql_key,
                bucket_key_of(Path::new(path), size, "folder"),
                "the folder of {path}"
            );

            let sql_name: String = connection
                .query_row(
                    &format!("SELECT {}", name_bucket_sql("?1")),
                    params![path],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(
                sql_name,
                bucket_key_of(Path::new(path), size, "name"),
                "the name of {path}"
            );

            let sql_kind: String = connection
                .query_row(
                    &format!("SELECT {}", kind_bucket_sql("?1")),
                    params![path],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(
                sql_kind,
                bucket_key_of(Path::new(path), size, "kind"),
                "the kind of {path}"
            );
        }

        // The band of the size is the same in SQL and in Rust.
        for size in [
            0u64,
            1,
            1023,
            1024,
            1025,
            1048575,
            1048576,
            1073741823,
            1073741824,
            1099511627775,
            1099511627776,
            1125899906842623,
            1125899906842624,
            1152921504606846975,
            1152921504606846976,
            u64::MAX,
        ] {
            // The size is read as the number the database holds, and a
            // size that does not fit in it is in the biggest band.
            let stored = size.min(i64::MAX as u64) as i64;
            let sql_band: String = connection
                .query_row(
                    &format!("SELECT {}", size_bucket_sql("?1")),
                    params![stored],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(
                sql_band,
                size_band(size),
                "the band of {size} bytes"
            );
        }
    }

    #[test]
    fn groups_are_stored_and_read_back() {
        let dir = temp_dir("groups");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 1)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.total, 1);
        assert_eq!(page.groups.len(), 1);
        assert_eq!(page.groups[0].members.len(), 2);
        assert_eq!(page.groups[0].members[1].volume, 1);
        assert_eq!(page.duplicate_data, 5);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_are_put_in_buckets_by_their_folder() {
        let dir = temp_dir("buckets");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        // Two groups whose copies live in the same folder, and one
        // whose copies live in another.
        let mut groups = Vec::new();

        for index in 0..3u64 {
            let a = one.join(format!("a{index}.txt"));
            let b = two.join(format!("b{index}.txt"));
            std::fs::write(&a, b"hello").unwrap();
            std::fs::write(&b, b"hello").unwrap();

            groups.push(DuplicateGroup {
                id: index + 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let buckets = store
            .query_buckets(&BucketQuery {
                limit: 10,
                by: "folder".into(),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();

        // The first copy of every group is in `one`, so every group is
        // in the bucket of `one`.
        assert_eq!(buckets.buckets.len(), 1);
        assert_eq!(buckets.buckets[0].groups, 3);
        assert_eq!(buckets.buckets[0].files, 6);
        assert_eq!(buckets.buckets[0].duplicate_data, 15);
        assert_eq!(buckets.total_buckets, 1);
        assert_eq!(buckets.total_files, 6);
        assert_eq!(buckets.total_duplicate_data, 15);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_are_put_in_buckets_by_their_name() {
        let dir = temp_dir("buckets-name");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        let a = one.join("same.txt");
        let b = two.join("same.txt");
        let c = one.join("other.txt");
        let d = two.join("other.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"world").unwrap();
        std::fs::write(&d, b"world").unwrap();

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[
            DuplicateGroup {
                id: 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            },
            DuplicateGroup {
                id: 2,
                members: vec![member(&c, 0), member(&d, 0)],
                size: 5,
                hash: ContentHash([8; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            },
        ])
        .unwrap();

        let buckets = store
            .query_buckets(&BucketQuery {
                limit: 10,
                by: "name".into(),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();

        assert_eq!(buckets.buckets.len(), 2);

        let labels: Vec<&str> = buckets.buckets.iter().map(|b| b.label.as_str()).collect();
        assert!(labels.contains(&"same.txt"));
        assert!(labels.contains(&"other.txt"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_search_filters_the_buckets() {        let dir = temp_dir("search");
        let a = dir.join("alpha.txt");
        let b = dir.join("beta.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let found = store
            .query_groups(&GroupQuery {
                limit: 10,
                search: Some("alpha".into()),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(found.total, 1);

        let missing = store
            .query_groups(&GroupQuery {
                limit: 10,
                search: Some("zzz".into()),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(missing.total, 0);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_are_put_in_buckets_by_their_kind() {
        let dir = temp_dir("buckets-kind");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        // A text group and an image group.
        let mut groups = Vec::new();

        for index in 0..2u64 {
            let a = one.join(format!("a{index}.txt"));
            let b = two.join(format!("b{index}.txt"));
            std::fs::write(&a, b"hello").unwrap();
            std::fs::write(&b, b"hello").unwrap();

            groups.push(DuplicateGroup {
                id: index + 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let a = one.join("photo.png");
        let b = two.join("photo.png");
        std::fs::write(&a, b"world").unwrap();
        std::fs::write(&b, b"world").unwrap();

        groups.push(DuplicateGroup {
            id: 3,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([8; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        });

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let buckets = store
            .query_buckets(&BucketQuery {
                limit: 10,
                by: "kind".into(),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();

        assert_eq!(buckets.buckets.len(), 2);

        let labels: Vec<&str> = buckets.buckets.iter().map(|b| b.label.as_str()).collect();
        assert!(labels.contains(&".txt"));
        assert!(labels.contains(&".png"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_are_put_in_buckets_by_their_category() {
        let dir = temp_dir("buckets-category");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        // A document and a picture.
        let mut groups = Vec::new();

        for index in 0..2u64 {
            let a = one.join(format!("a{index}.txt"));
            let b = two.join(format!("b{index}.txt"));
            std::fs::write(&a, b"hello").unwrap();
            std::fs::write(&b, b"hello").unwrap();

            groups.push(DuplicateGroup {
                id: index + 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let a = one.join("photo.png");
        let b = two.join("photo.png");
        std::fs::write(&a, b"world").unwrap();
        std::fs::write(&b, b"world").unwrap();

        groups.push(DuplicateGroup {
            id: 3,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([8; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        });

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let buckets = store
            .query_buckets(&BucketQuery {
                limit: 10,
                by: "category".into(),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();

        assert_eq!(buckets.buckets.len(), 2);

        let labels: Vec<&str> = buckets.buckets.iter().map(|b| b.label.as_str()).collect();
        assert!(labels.contains(&"Documents"));
        assert!(labels.contains(&"Images"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_are_put_in_buckets_by_their_size() {
        let dir = temp_dir("buckets-size");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        let mut groups = Vec::new();

        for index in 0..2u64 {
            let a = one.join(format!("a{index}.bin"));
            let b = two.join(format!("b{index}.bin"));
            std::fs::write(&a, b"hello").unwrap();
            std::fs::write(&b, b"hello").unwrap();

            groups.push(DuplicateGroup {
                id: index + 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let buckets = store
            .query_buckets(&BucketQuery {
                limit: 10,
                by: "size".into(),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();

        assert_eq!(buckets.buckets.len(), 1);
        assert_eq!(buckets.buckets[0].label, "<1 KB");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_groups_of_one_bucket_are_read_on_their_own() {
        let dir = temp_dir("bucket-groups");
        let one = dir.join("one");
        let two = dir.join("two");
        std::fs::create_dir_all(&one).unwrap();
        std::fs::create_dir_all(&two).unwrap();

        let a = one.join("a.txt");
        let b = two.join("a.txt");
        let c = one.join("c.txt");
        let d = two.join("c.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"world").unwrap();
        std::fs::write(&d, b"world").unwrap();

        let groups = vec![
            DuplicateGroup {
                id: 1,
                members: vec![member(&a, 0), member(&b, 0)],
                size: 5,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            },
            DuplicateGroup {
                id: 2,
                members: vec![member(&c, 0), member(&d, 0)],
                size: 5,
                hash: ContentHash([8; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            },
        ];

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        let filter = Filter {
            search: None,
            volume: None,
            identical: None,
            folder: None,
            min_copies: 1,
            extensions: Vec::new(),
        };

        // Both groups have their first copy in `one`, so the bucket of
        // `one` holds both of them.
        let held = store
            .bucket_groups(&one.to_string_lossy(), "folder", &filter, 0, 0)
            .unwrap();
        assert_eq!(held.len(), 2);

        let empty = store
            .bucket_groups("/nowhere", "folder", &filter, 0, 0)
            .unwrap();
        assert!(empty.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_volume_filter_selects_the_groups_that_touch_it() {        let dir = temp_dir("volume");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 3)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        let found = store
            .query_groups(&GroupQuery {
                limit: 10,
                volume: Some(3),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(found.total, 1);

        let other = store
            .query_groups(&GroupQuery {
                limit: 10,
                volume: Some(9),
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(
            other.total, 0,
            "a volume that no member is on must not match"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_intent_is_recorded_before_the_move() {
        let dir = temp_dir("intent");
        let file = dir.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();
        let meta = FileMeta::read(&std::fs::metadata(&file).unwrap());

        let store = open_in_memory().unwrap();
        let id = store
            .record_intent(
                "batch-1",
                &file,
                Some(&VolumeIdentity {
                    uuid: Some("UUID".to_string()),
                    device: 7,
                    ..identity_of(std::path::Path::new("/")).unwrap()
                }),
                &meta,
                Some("hash"),
                None,
            )
            .unwrap();

        let unfinished = store.unfinished().unwrap();
        assert_eq!(unfinished.len(), 1);
        assert_eq!(unfinished[0].id, id);

        store
            .record_done(id, &dir.join(".Trash/a.txt"), None)
            .unwrap();
        assert!(store.unfinished().unwrap().is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_failure_is_recorded() {
        let dir = temp_dir("failed");
        let file = dir.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();
        let meta = FileMeta::read(&std::fs::metadata(&file).unwrap());

        let store = open_in_memory().unwrap();
        let id = store
            .record_intent("batch-1", &file, None, &meta, None, None)
            .unwrap();
        store.record_failed(id, "no trash").unwrap();

        let ops = store.operations(Some("batch-1"), 10).unwrap();
        assert_eq!(ops.len(), 1);
        assert_eq!(ops[0].state, STATE_FAILED);
        assert_eq!(ops[0].failure.as_deref(), Some("no trash"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_log_does_not_grow_without_end() {
        let dir = temp_dir("trim");
        let store = open_in_memory().unwrap();

        // Fifty rows are written, and the newest five are kept.
        for index in 0..50 {
            let file = dir.join(format!("file-{index}.txt"));
            std::fs::write(&file, b"hello").unwrap();
            let meta = FileMeta::read(&std::fs::metadata(&file).unwrap());
            store
                .record_intent("batch-1", &file, None, &meta, None, None)
                .unwrap();
        }

        store.trim_operations(5).unwrap();

        let ops = store.operations(Some("batch-1"), 100).unwrap();
        assert_eq!(ops.len(), 5);

        // The newest rows are the ones that are kept.
        assert_eq!(ops[0].original_path, dir.join("file-49.txt"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_file_that_was_put_back_is_kept_longer() {
        let dir = temp_dir("trim-restored");
        let store = open_in_memory().unwrap();

        let mut ids = Vec::new();
        for index in 0..20 {
            let file = dir.join(format!("file-{index}.txt"));
            std::fs::write(&file, b"hello").unwrap();
            let meta = FileMeta::read(&std::fs::metadata(&file).unwrap());
            ids.push(
                store
                    .record_intent("batch-1", &file, None, &meta, None, None)
                    .unwrap(),
            );
        }

        // The oldest row is put back.
        store.record_restored(ids[0]).unwrap();

        store.trim_operations(5).unwrap();

        let ops = store.operations(Some("batch-1"), 100).unwrap();

        // The five newest rows and the one that was put back.
        assert_eq!(ops.len(), 6);
        assert!(ops.iter().any(|op| op.id == ids[0]));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_space_of_the_deleted_rows_is_given_back() {
        let dir = temp_dir("compact");
        let path = dir.join("store.db");

        {
            let store = crate::storage::open(&path).unwrap();
            for index in 0..2000 {
                let file = dir.join(format!("file-{index}.txt"));
                std::fs::write(&file, b"hello").unwrap();
                let meta = FileMeta::read(&std::fs::metadata(&file).unwrap());
                store
                    .record_intent("batch-1", &file, None, &meta, None, None)
                    .unwrap();
            }
            store.trim_operations(10).unwrap();
            store.compact().unwrap();
        }

        // The file holds ten rows, so it is small. Without the packing
        // it would still be the size of the two thousand rows.
        let size = std::fs::metadata(&path).unwrap().len();
        assert!(size < 200_000, "the file did not shrink: {size}");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_store_from_another_version_is_refused() {
        let dir = temp_dir("version");
        let path = dir.join("store.db");
        {
            let store = open(&path).unwrap();
            store
                .connection
                .execute(
                    "UPDATE meta SET value = '999' WHERE key = 'schema_version'",
                    [],
                )
                .unwrap();
        }
        assert!(open(&path).is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A rule chooses the keeper of a group.
    ///
    /// The rule is applied to the members of the group, and the one
    /// that wins is the keeper. The keeper the user chose by hand is
    /// not overwritten: a rule is a default, not an order.
    #[test]
    fn a_rule_chooses_the_keeper_of_a_group() {
        let dir = temp_dir("keeper-rule");
        let deep = dir.join("a").join("b");
        std::fs::create_dir_all(&deep).unwrap();
        let shallow = dir.join("c");
        std::fs::create_dir_all(&shallow).unwrap();
        let first = deep.join("one.txt");
        let second = shallow.join("two.txt");
        std::fs::write(&first, b"hello").unwrap();
        std::fs::write(&second, b"hello").unwrap();

        let group = DuplicateGroup {
            id: 1,
            members: vec![member(&first, 0), member(&second, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[group]).unwrap();

        // The shortest path is the keeper.
        store.apply_keeper_rule("shortest_path").unwrap();
        let keepers = store.keepers().unwrap();
        assert_eq!(keepers.len(), 1);
        assert_eq!(keepers[0].1, shallow.join("two.txt"));

        // A keeper that was chosen by hand is not overwritten.
        store.set_keeper(1, &first).unwrap();
        store.apply_keeper_rule("longest_path").unwrap();
        let keepers = store.keepers().unwrap();
        assert_eq!(keepers.len(), 1);
        assert_eq!(keepers[0].1, first);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The groups are sorted and counted by the query.
    ///
    /// The order is asked for in the query, so that the window holds
    /// one page and not the whole result set.
    #[test]
    fn the_groups_are_sorted_and_counted() {
        let dir = temp_dir("sort");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        let c = dir.join("c.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"a longer piece of content").unwrap();

        let small = DuplicateGroup {
            id: 1,
            members: vec![member(&a, 0), member(&b, 0)],
            size: 5,
            hash: ContentHash([7; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };
        let large = DuplicateGroup {
            id: 2,
            members: vec![member(&c, 0)],
            size: 24,
            hash: ContentHash([8; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        };

        let mut store = open_in_memory().unwrap();
        store.store_groups(&[small, large]).unwrap();

        // A group with one copy is not a group of duplicates.
        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.total, 2);

        // The same query, but only groups with two copies are asked for.
        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 2,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.total, 1);
        assert_eq!(page.groups[0].id, 1);
        assert_eq!(page.duplicate_data, 5);
        assert_eq!(page.files, 2);

        // The largest group is first when the order says so.
        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                sort: "size".into(),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.groups[0].id, 2);

        // The other way round: the smallest group is first.
        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                sort: "size".into(),
                descending: true,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.groups[0].id, 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The buckets can be put in order, in both directions.
    ///
    /// The buckets come first by the space that can be freed, because
    /// that is the order the user gets the most out of. The user can
    /// ask for the number of files, and for the other way round.
    #[test]
    fn the_buckets_are_sorted() {
        let dir = temp_dir("bucket-sort");

        // Two folders: one with many small groups, one with one big
        // group.
        let small = dir.join("small");
        let big = dir.join("big");
        std::fs::create_dir_all(&small).unwrap();
        std::fs::create_dir_all(&big).unwrap();

        let mut groups = Vec::new();

        for index in 0..3 {
            let path = small.join(format!("s{index}.txt"));
            std::fs::write(&path, b"same small content").unwrap();
            groups.push(DuplicateGroup {
                id: index as u64 + 1,
                members: vec![member(&path, 0)],
                size: 18,
                hash: ContentHash([7; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let big_path = big.join("b.txt");
        std::fs::write(&big_path, vec![9u8; 500]).unwrap();
        groups.push(DuplicateGroup {
            id: 99,
            members: vec![member(&big_path, 0)],
            size: 500,
            hash: ContentHash([8; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        });

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        // By the space that can be freed: the big group comes first.
        let page = store
            .query_buckets(&BucketQuery {
                limit: 10,
                min_copies: 1,
                by: "folder".into(),
                sort: "freed".into(),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.buckets.len(), 2);
        assert!(
            page.buckets[0].duplicate_data >= page.buckets[1].duplicate_data,
            "the buckets are not in the order of the space that can be freed"
        );

        // By the number of files: the folder with the most files comes
        // first.
        let page = store
            .query_buckets(&BucketQuery {
                limit: 10,
                min_copies: 1,
                by: "folder".into(),
                sort: "files".into(),
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.buckets[0].files, 3, "the wrong bucket comes first");

        // The other way round: the fewest files come first.
        let page = store
            .query_buckets(&BucketQuery {
                limit: 10,
                min_copies: 1,
                by: "folder".into(),
                sort: "files".into(),
                descending: true,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page.buckets[0].files, 1, "the wrong bucket comes first");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The order by name keeps the copies of a group together.
    ///
    /// The rows are put into groups in the order they come back, so the
    /// rows of a group have to be next to each other. The order by name
    /// sorts the rows by path, and the paths of two groups can be
    /// interleaved: a group with "apple.txt" and "date.txt" and a group
    /// with "banana.txt" and "cherry.txt" come out in the order
    /// apple, banana, cherry, date.
    #[test]
    fn an_extension_filter_selects_the_groups_of_that_kind() {
        let dir = temp_dir("extensions");

        let pdf1 = dir.join("a.pdf");
        let pdf2 = dir.join("b.pdf");
        let swift1 = dir.join("a.swift");
        let swift2 = dir.join("b.swift");

        for path in [&pdf1, &pdf2, &swift1, &swift2] {
            std::fs::write(path, b"same").unwrap();
        }

        let mut store = open_in_memory().unwrap();
        store
            .store_groups(&[
                DuplicateGroup {
                    id: 1,
                    members: vec![member(&pdf1, 0), member(&pdf2, 0)],
                    size: 4,
                    hash: ContentHash([1; 32]),
                    kind: GroupKind::Identical,
                    suggested_keeper: None,
                },
                DuplicateGroup {
                    id: 2,
                    members: vec![member(&swift1, 0), member(&swift2, 0)],
                    size: 4,
                    hash: ContentHash([2; 32]),
                    kind: GroupKind::Identical,
                    suggested_keeper: None,
                },
            ])
            .unwrap();

        // No filter, both groups.
        let all = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(all.total, 2, "the groups were not read");

        // One extension, one group.
        let pdfs = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                extensions: vec!["pdf".to_string()],
                ..Default::default()
            })
            .unwrap();
        assert_eq!(pdfs.total, 1, "the extension filter did not work");
        assert!(
            pdfs.groups[0]
                .members
                .iter()
                .all(|m| m.path.to_string_lossy().ends_with(".pdf")),
            "the wrong group was left"
        );

        // Two extensions, both groups.
        let both = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                extensions: vec!["pdf".to_string(), "swift".to_string()],
                ..Default::default()
            })
            .unwrap();
        assert_eq!(both.total, 2, "the two extensions were not both kept");

        // The count is the count of what matches, and not of what is
        // on the page.
        let one = store
            .query_groups(&GroupQuery {
                limit: 1,
                min_copies: 1,
                extensions: vec!["pdf".to_string()],
                ..Default::default()
            })
            .unwrap();
        assert_eq!(one.total, 1, "the count is wrong");
        assert_eq!(one.files, 2, "the count of the files is wrong");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_order_by_name_keeps_the_copies_of_a_group_together() {
        let dir = temp_dir("sort-name");

        // The names are interleaved on purpose.
        let a1 = dir.join("apple.txt");
        let a2 = dir.join("date.txt");
        let b1 = dir.join("banana.txt");
        let b2 = dir.join("cherry.txt");

        for path in [&a1, &a2, &b1, &b2] {
            std::fs::write(path, b"same").unwrap();
        }

        let mut store = open_in_memory().unwrap();
        store
            .store_groups(&[
                DuplicateGroup {
                    id: 1,
                    members: vec![member(&a1, 0), member(&a2, 0)],
                    size: 4,
                    hash: ContentHash([1; 32]),
                    kind: GroupKind::Identical,
                    suggested_keeper: None,
                },
                DuplicateGroup {
                    id: 2,
                    members: vec![member(&b1, 0), member(&b2, 0)],
                    size: 4,
                    hash: ContentHash([2; 32]),
                    kind: GroupKind::Identical,
                    suggested_keeper: None,
                },
            ])
            .unwrap();

        let page = store
            .query_groups(&GroupQuery {
                limit: 10,
                min_copies: 1,
                sort: "name".into(),
                ..Default::default()
            })
            .unwrap();

        assert_eq!(page.total, 2, "a group was lost by the order");

        // Every group has both of its copies, and only its own.
        for group in &page.groups {
            assert_eq!(
                group.members.len(),
                2,
                "group {} has {} copies",
                group.id,
                group.members.len()
            );
        }

        let all: Vec<String> = page
            .groups
            .iter()
            .flat_map(|g| {
                g.members
                    .iter()
                    .map(|m| m.path.to_string_lossy().into_owned())
            })
            .collect();
        assert_eq!(all.len(), 4, "a copy was lost by the order");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A page holds groups, and not rows.
    ///
    /// A group of three copies is three rows. A page of a hundred rows
    /// would hold thirty-odd groups, and the last group of the page
    /// would be cut in half. The page has to hold the groups it says
    /// it holds, and every one of them has to be whole.
    #[test]
    fn a_page_holds_whole_groups() {
        let dir = temp_dir("page");

        // Ten groups of three copies each.
        let mut groups = Vec::new();
        for id in 1..=10u64 {
            let mut members = Vec::new();
            for copy in 0..3 {
                let path = dir.join(format!("group{id}-copy{copy}.txt"));
                std::fs::write(&path, b"same").unwrap();
                members.push(member(&path, 0));
            }
            groups.push(DuplicateGroup {
                id,
                members,
                size: 4,
                hash: ContentHash([id as u8; 32]),
                kind: GroupKind::Identical,
                suggested_keeper: None,
            });
        }

        let mut store = open_in_memory().unwrap();
        store.store_groups(&groups).unwrap();

        // A page of four groups holds four groups.
        let page = store
            .query_groups(&GroupQuery {
                limit: 4,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(
            page.groups.len(),
            4,
            "the page holds the wrong number of groups"
        );
        for group in &page.groups {
            assert_eq!(group.members.len(), 3, "group {} was cut in half", group.id);
        }

        // The next page holds the next four groups, and none of the
        // groups of the first page is in it again.
        let page2 = store
            .query_groups(&GroupQuery {
                limit: 4,
                offset: 4,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page2.groups.len(), 4);

        let first: Vec<u64> = page.groups.iter().map(|g| g.id).collect();
        let second: Vec<u64> = page2.groups.iter().map(|g| g.id).collect();
        for id in &second {
            assert!(!first.contains(id), "group {id} is on both pages");
        }

        // The last page holds what is left.
        let page3 = store
            .query_groups(&GroupQuery {
                limit: 4,
                offset: 8,
                min_copies: 1,
                ..Default::default()
            })
            .unwrap();
        assert_eq!(page3.groups.len(), 2);

        // Every group is on one of the pages.
        let mut all: Vec<u64> = first;
        all.extend(second);
        all.extend(page3.groups.iter().map(|g| g.id));
        all.sort_unstable();
        assert_eq!(all, (1..=10u64).collect::<Vec<_>>());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A store of an older version is brought up to date.
    ///
    /// The log of what was done is kept, because it has to outlive a
    /// crash. The results are thrown away, because the next scan makes
    /// them again.
    #[test]
    fn an_older_store_is_brought_up_to_date() {
        let dir = temp_dir("migrate");
        let path = dir.join("store.db");

        // A store of the first version.
        {
            let store = open(&path).unwrap();
            store
                .connection
                .execute(
                    "UPDATE meta SET value = '1' WHERE key = 'schema_version'",
                    [],
                )
                .unwrap();
            store
                .connection
                .execute("ALTER TABLE members DROP COLUMN keeper_manual", [])
                .unwrap();
        }

        // Opening it again brings it up to date.
        {
            let store = open(&path).unwrap();
            let version: String = store
                .connection
                .query_row(
                    "SELECT value FROM meta WHERE key = 'schema_version'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(version, SCHEMA_VERSION.to_string());
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A store of the third version is brought up to date.
    ///
    /// The third version kept only the seconds of the timestamps of a
    /// file. The nanoseconds and the status change time are needed to
    /// tell a file that was replaced from one that was not, and they are
    /// added here.
    ///
    /// The results of the old scan are thrown away: the times that are
    /// in the old rows are the seconds of a file that may have changed
    /// since, and a check against a half-known time cannot be trusted.
    #[test]
    fn a_store_of_the_third_version_is_brought_up_to_date() {
        let dir = temp_dir("migrate3");
        let path = dir.join("store.db");

        {
            let store = open(&path).unwrap();
            store
                .connection
                .execute(
                    "UPDATE meta SET value = '3' WHERE key = 'schema_version'",
                    [],
                )
                .unwrap();

            // The columns of the fourth version are taken away, so that
            // the store looks the way it looked in the third.
            for column in ["mtime_ns", "ctime", "ctime_ns"] {
                store
                    .connection
                    .execute(&format!("ALTER TABLE members DROP COLUMN {column}"), [])
                    .unwrap();
            }

            // A row of the third version.
            store
                .connection
                .execute(
                    "INSERT INTO groups(id, size, hash, identical_metadata, first_path, copies)
                     VALUES (1, 5, 'x', 1, '/a', 1)",
                    [],
                )
                .unwrap();
            store
                .connection
                .execute(
                    "INSERT INTO members(group_id, path, volume, size, mtime, ino, dev, nlink,
                                         hard_link, verification, keeper)
                     VALUES (1, '/a', 0, 5, 100, 7, 8, 1, 0, 'Verified', 0)",
                    [],
                )
                .unwrap();
        }

        {
            let store = open(&path).unwrap();

            let version: String = store
                .connection
                .query_row(
                    "SELECT value FROM meta WHERE key = 'schema_version'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(version, SCHEMA_VERSION.to_string());

            // The columns are there.
            for column in ["mtime_ns", "ctime", "ctime_ns"] {
                assert!(
                    store.has_column("members", column).unwrap(),
                    "the column {column} is missing"
                );
            }

            // The results of the old scan are gone, and the next scan
            // makes them again.
            let count: u64 = store
                .connection
                .query_row("SELECT COUNT(*) FROM members", [], |row| row.get(0))
                .unwrap();
            assert_eq!(count, 0);
        }

        let _ = std::fs::remove_dir_all(&dir);
    }
}
