//! The folder browser.
//!
//! The folder panel shows what is in a directory, on demand. Nothing is
//! read until the user opens a directory, and a directory is read only
//! once, when it is opened.
//!
//! A directory that holds a hundred thousand files is a problem for the
//! display and not for the disk: the entries are read, sorted in bounded
//! chunks and handed over as pages.

use std::path::{Path, PathBuf};
use std::time::SystemTime;

use serde::{Deserialize, Serialize};

/// The kind of an entry in a directory.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub enum EntryKind {
    /// A regular file.
    File,
    /// A directory.
    Directory,
    /// A symbolic link.
    Symlink,
    /// Anything else.
    Other,
}

/// One entry of a directory listing.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DirEntry {
    /// The path of the entry.
    pub path: PathBuf,
    /// The name of the entry.
    pub name: String,
    /// The kind of the entry.
    pub kind: EntryKind,
    /// The logical size, for a file.
    pub size: u64,
    /// The modification time, as a Unix timestamp.
    pub modified: i64,
    /// Whether the entry is hidden.
    pub hidden: bool,
}

/// A directory listing.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DirListing {
    /// The directory that was listed.
    pub path: PathBuf,
    /// The entries, sorted.
    pub entries: Vec<DirEntry>,
    /// The number of files directly in the directory.
    pub files: usize,
    /// The number of directories directly in the directory.
    pub directories: usize,
    /// The number of entries that could not be read.
    pub unreadable: usize,
    /// The number of duplicate files in this directory, when it is known.
    ///
    /// `None` means "not scanned", which is not the same as zero.
    pub duplicates: Option<u64>,
    /// The size of the duplicated data in this directory, when it is known.
    pub duplicate_bytes: Option<u64>,
}

/// How the entries of a listing are sorted.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SortOrder {
    /// By name.
    Name,
    /// By size, largest first.
    Size,
    /// By modification time, newest first.
    Modified,
    /// By kind, then by name.
    Kind,
}

/// Reads a directory.
///
/// Only the directory itself is read. A subdirectory is not entered, and
/// no file in it is opened.
pub fn list(path: &Path, sort: SortOrder, descending: bool) -> DirListing {
    let mut entries = Vec::new();
    let mut unreadable = 0;

    let read = match std::fs::read_dir(path) {
        Ok(read) => read,
        Err(_) => {
            return DirListing {
                path: path.to_path_buf(),
                entries: Vec::new(),
                files: 0,
                directories: 0,
                unreadable: 1,
                duplicates: None,
                duplicate_bytes: None,
            }
        }
    };

    for entry in read {
        let Ok(entry) = entry else {
            unreadable += 1;
            continue;
        };

        let entry_path = entry.path();
        let name = entry.file_name().to_string_lossy().into_owned();

        // The metadata is read without following a link, so a link to a
        // directory is a link and not a directory.
        let Ok(meta) = entry.metadata() else {
            unreadable += 1;
            continue;
        };

        let kind = if meta.is_dir() {
            EntryKind::Directory
        } else if meta.is_file() {
            EntryKind::File
        } else {
            EntryKind::Other
        };

        let modified = meta
            .modified()
            .ok()
            .and_then(|time| time.duration_since(SystemTime::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);

        entries.push(DirEntry {
            path: entry_path,
            hidden: name.starts_with('.'),
            name,
            kind,
            size: if kind == EntryKind::File {
                meta.len()
            } else {
                0
            },
            modified,
        });
    }

    let files = entries.iter().filter(|e| e.kind == EntryKind::File).count();
    let directories = entries
        .iter()
        .filter(|e| e.kind == EntryKind::Directory)
        .count();

    sort_entries(&mut entries, sort, descending);

    DirListing {
        path: path.to_path_buf(),
        entries,
        files,
        directories,
        unreadable,
        duplicates: None,
        duplicate_bytes: None,
    }
}

/// Sorts a listing.
pub fn sort_entries(entries: &mut [DirEntry], sort: SortOrder, descending: bool) {
    entries.sort_by(|a, b| {
        let ordering = match sort {
            SortOrder::Name => a.name.to_lowercase().cmp(&b.name.to_lowercase()),
            SortOrder::Size => a.size.cmp(&b.size),
            SortOrder::Modified => a.modified.cmp(&b.modified),
            SortOrder::Kind => a.kind.cmp(&b.kind).then_with(|| a.name.cmp(&b.name)),
        };
        if descending {
            ordering.reverse()
        } else {
            ordering
        }
    });
}

/// The size of a directory, counted recursively.
///
/// This is expensive on a large tree, so it is only ever run when the
/// user asks for it.
pub fn folder_size(path: &Path, cancel: &std::sync::atomic::AtomicBool) -> Option<u64> {
    let mut stack = vec![path.to_path_buf()];
    let mut total = 0u64;

    while let Some(directory) = stack.pop() {
        if cancel.load(std::sync::atomic::Ordering::Relaxed) {
            return None;
        }
        let Ok(read) = std::fs::read_dir(&directory) else {
            continue;
        };
        for entry in read.flatten() {
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if meta.is_dir() {
                stack.push(entry.path());
            } else if meta.is_file() {
                total += meta.len();
            }
        }
    }

    Some(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-browser-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_directory_is_listed_without_being_entered() {
        let dir = temp_dir("list");
        std::fs::write(dir.join("a.txt"), b"hello").unwrap();
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        std::fs::write(dir.join("sub/deep.txt"), b"deep").unwrap();

        let listing = list(&dir, SortOrder::Name, false);
        assert_eq!(listing.files, 1);
        assert_eq!(listing.directories, 1);
        assert_eq!(listing.entries.len(), 2);
        assert!(listing
            .entries
            .iter()
            .all(|e| e.path.parent() == Some(dir.as_path())));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_missing_directory_does_not_panic() {
        let listing = list(Path::new("/definitely/not/here"), SortOrder::Name, false);
        assert!(listing.entries.is_empty());
        assert_eq!(listing.unreadable, 1);
        assert_eq!(listing.duplicates, None);
    }

    #[test]
    fn the_entries_are_sorted() {
        let dir = temp_dir("sort");
        std::fs::write(dir.join("c.txt"), b"c").unwrap();
        std::fs::write(dir.join("a.txt"), b"a").unwrap();
        std::fs::write(dir.join("b.txt"), b"bb").unwrap();

        let listing = list(&dir, SortOrder::Size, true);
        assert_eq!(listing.entries[0].name, "b.txt");

        let listing = list(&dir, SortOrder::Name, false);
        assert_eq!(listing.entries[0].name, "a.txt");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_folder_size_is_counted_recursively() {
        let dir = temp_dir("size");
        std::fs::write(dir.join("a.txt"), b"hello").unwrap();
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        std::fs::write(dir.join("sub/b.txt"), b"world").unwrap();

        let size = folder_size(&dir, &std::sync::atomic::AtomicBool::new(false)).unwrap();
        assert_eq!(size, 10);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
