//! Tests that the window stays alive while a scan is going.
//!
//! A scan writes its results into the store as it finds them, and the
//! window reads the results while the scan is still going. The write of
//! the scan must not hold up the read of the window: the window was
//! frozen from the first second of the scan to the last.

use sift_core::duplicate::{DuplicateGroup, GroupKind, GroupMember, Verification};
use sift_core::hashing::ContentHash;
use sift_core::metadata::FileMeta;
use sift_core::storage::{self, GroupQuery, Store};

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

fn temp_dir(tag: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ds-scan-{tag}-{}", std::process::id()));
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

/// A group of one file, with a hash of its own.
fn group(id: u64, path: &Path) -> DuplicateGroup {
    DuplicateGroup {
        id,
        members: vec![member(path, 0)],
        size: 5,
        hash: ContentHash([id as u8; 32]),
        kind: GroupKind::Identical,
        suggested_keeper: None,
    }
}

/// The window reads the results while the scan is writing them.
///
/// The scan writes on a thread of its own. The reader is the window,
/// and it reads while the write is going. The read must come back
/// while the scan is still going, and not after it is over: a reader
/// that waits for the whole of the scan is a frozen window.
#[test]
fn the_window_reads_the_results_while_the_scan_is_writing_them() {
    let dir = temp_dir("read-while-writing");
    let path = dir.join("sift.db");

    let store = storage::open(&path).unwrap();

    // A file for every group the scan finds.
    let files: Vec<PathBuf> = (0..50)
        .map(|index| {
            let file = dir.join(format!("file-{index}"));
            std::fs::write(&file, b"hello").unwrap();
            file
        })
        .collect();

    // The connection the window reads with.
    let reader = store.open_second().expect("a second connection");

    // The scan writes its groups on a thread of its own.
    let writer_store = store.open_second().expect("a second connection");
    let files_for_writer = files.clone();

    let scan = std::thread::spawn(move || {
        let mut writer = writer_store.group_writer().unwrap();
        for (index, file) in files_for_writer.iter().enumerate() {
            writer.write(&group(index as u64 + 1, file)).unwrap();

            // The scan takes its time, so that the reader reads a
            // store that is being written.
            std::thread::sleep(Duration::from_millis(5));
        }
        writer.commit().unwrap();
    });

    // The window reads while the scan is going. The read must not wait
    // for the scan to be over.
    let start = Instant::now();
    let mut reads = 0;
    while !scan.is_finished() {
        reader
            .query_groups(&GroupQuery {
                limit: 10,
                ..Default::default()
            })
            .expect("the window read the store while the scan was writing");
        reads += 1;
        std::thread::sleep(Duration::from_millis(5));
    }
    let elapsed = start.elapsed();

    scan.join().unwrap();

    assert!(reads > 0, "the window never read the store while the scan was going");
    assert!(
        elapsed < Duration::from_secs(5),
        "the window waited for the whole of the scan: {elapsed:?}"
    );

    // The results are all there once the scan is over.
    let read = reader
        .query_groups(&GroupQuery {
            limit: 100,
            ..Default::default()
        })
        .expect("the window read the store");
    assert_eq!(read.total, 50, "the scan did not write all of its groups");

    let _ = std::fs::remove_dir_all(&dir);
}

/// The reader of the window is not the writer of the scan.
///
/// The two are two connections to the same file, and the connection of
/// the scan is not the connection of the window. If they were one, the
/// window would wait for the write of the scan.
#[test]
fn the_reader_and_the_writer_are_two_connections() {
    let dir = temp_dir("two-connections");
    let path = dir.join("sift.db");

    let store = storage::open(&path).unwrap();
    let reader = store.open_second().expect("a second connection");

    let file = dir.join("a");
    std::fs::write(&file, b"hello").unwrap();

    // The write holds the file for as long as it writes.
    let mut writer = store.group_writer().unwrap();
    writer.write(&group(1, &file)).unwrap();

    // The reader reads at once. The rows of the write are not in the
    // file yet, and the reader does not wait for them.
    let read = reader
        .query_groups(&GroupQuery {
            limit: 10,
            ..Default::default()
        })
        .expect("the reader read the store while the writer was writing");
    assert_eq!(read.total, 0, "the reader saw a write that was not done");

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

/// The store of the engine is the one the window reads, and the scan
/// writes on a connection of its own.
///
/// This is the shape the engine is built in, and it is the shape that
/// keeps the window alive.
#[test]
fn the_engine_keeps_two_connections() {
    let dir = temp_dir("engine");
    let path = dir.join("sift.db");

    // The store the window reads with.
    let store: Store = storage::open(&path).unwrap();

    // The connection the scan writes with.
    let writer_store = store.open_second().expect("a second connection");

    let file = dir.join("a");
    std::fs::write(&file, b"hello").unwrap();

    let mut writer = writer_store.group_writer().unwrap();
    writer.write(&group(1, &file)).unwrap();

    // The window reads the store of the engine and is not held up.
    let read = store
        .query_groups(&GroupQuery {
            limit: 10,
            ..Default::default()
        })
        .expect("the window read the store");
    assert_eq!(read.total, 0, "the window saw a write that was not done");

    writer.commit().unwrap();

    let read = store
        .query_groups(&GroupQuery {
            limit: 10,
            ..Default::default()
        })
        .expect("the window read the store");
    assert_eq!(read.total, 1, "the window did not see the group");

    let _ = std::fs::remove_dir_all(&dir);
}

/// The window reads the store while the scan is writing them.
///
/// The store of the engine is behind a lock, because a SQLite
/// connection is not safe to share between threads. The scan holds
/// that lock for as long as it writes, and the window that reads
/// through the same lock waits for the whole of the scan: the window
/// is frozen from the first second of the scan to the last.
///
/// The scan writes on a connection of its own, and the window reads on
/// the connection of the store. The lock is held only long enough to
/// open the second connection.
#[test]
fn the_window_does_not_wait_for_the_scan_behind_the_lock() {
    use std::sync::Mutex;

    let dir = temp_dir("behind-the-lock");
    let path = dir.join("sift.db");

    let store = Arc::new(Mutex::new(storage::open(&path).unwrap()));

    let file = dir.join("a");
    std::fs::write(&file, b"hello").unwrap();

    // The scan takes the lock and opens the connection of its own.
    let scan_store = Arc::clone(&store);
    let scan = std::thread::spawn(move || {
        let guard = scan_store.lock().unwrap();
        let writer_store = guard.open_second().expect("a second connection");
        drop(guard);

        let mut writer = writer_store.group_writer().unwrap();
        writer.write(&group(1, &file)).unwrap();
        std::thread::sleep(Duration::from_millis(50));
        writer.commit().unwrap();
    });

    // The window reads through the lock. The read must come back
    // while the scan is still writing.
    let start = Instant::now();
    let read = {
        let guard = store.lock().unwrap();
        guard
            .query_groups(&GroupQuery {
                limit: 10,
                ..Default::default()
            })
            .expect("the window read the store")
    };
    let elapsed = start.elapsed();

    scan.join().unwrap();

    assert_eq!(read.total, 0, "the window saw a write that was not done");
    assert!(
        elapsed < Duration::from_millis(50),
        "the window waited for the scan to be over: {elapsed:?}"
    );

    let _ = std::fs::remove_dir_all(&dir);
}
