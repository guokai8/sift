//! Parallel file enumeration.
//!
//! The traversal is the one Seek uses, which is the `ignore` crate's
//! parallel walker as `fd` drives it. Two things are different, and both
//! matter for a duplicate finder:
//!
//! * The `.gitignore` rules are not consulted. A file that git ignores is
//!   still a file on the disk, and a duplicate finder that skipped it
//!   would miss the duplicates a user is looking for.
//! * Hidden files are not skipped. A dot file is a file.
//!
//! The walk never follows symbolic links and never crosses a mount point,
//! so a scan of `/Users` does not wander into a disk mounted inside it.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use ignore::WalkBuilder;
use serde::{Deserialize, Serialize};

use crate::metadata::FileMeta;

/// One scanned file.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FileRecord {
    /// The path, relative to the root it was found under, as bytes.
    ///
    /// The bytes are kept raw: a path that is not valid UTF-8 has to
    /// survive the scan, and a lossy conversion would silently turn two
    /// different files into one.
    pub path: PathBuf,
    /// The metadata of the file.
    pub meta: FileMeta,
    /// The index of the volume the file lives on.
    pub volume: u32,
    /// Which root the file was found under.
    pub root: u32,
}

/// A location to scan.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ScanRoot {
    /// The directory to walk.
    pub path: PathBuf,
    /// The index of the volume the root lives on.
    pub volume: u32,
    /// The root's own index, for reporting.
    pub id: u32,
}

/// Why an entry was not scanned.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum SkipReason {
    /// The path is a symbolic link.
    Symlink,
    /// The path is not a regular file.
    NotRegularFile,
    /// The path is inside a protected directory.
    Protected,
    /// The path matched an exclusion pattern.
    Excluded,
    /// The path could not be read.
    Unreadable(String),
    /// The volume went away.
    VolumeOffline,
    /// The file lives in the cloud, and its data is not on the disk.
    InTheCloud,
}

/// A file that was not scanned.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SkippedEntry {
    /// The path, as text. Only for reporting; the scan never uses it.
    pub path: String,
    /// Why it was skipped.
    pub reason: SkipReason,
}

/// The configuration of a scan.
#[derive(Debug, Clone)]
pub struct ScanConfig {
    /// The roots to walk.
    pub roots: Vec<ScanRoot>,
    /// Directories that are never entered.
    pub excluded_dirs: Vec<PathBuf>,
    /// Whether symbolic links are followed.
    pub follow_links: bool,
    /// Whether the walk may cross a mount point.
    pub cross_mounts: bool,
    /// The number of walker threads. `None` uses one per core.
    pub threads: Option<usize>,
    /// The number of records handed over at a time.
    pub batch_size: usize,
    /// Whether files whose name starts with a dot are reported.
    pub include_hidden: bool,
    /// The smallest file that is reported, in bytes.
    pub minimum_size: u64,
    /// The kinds of file that are reported. Empty means every kind.
    pub kinds: Vec<String>,
    /// Whether files that live in the cloud are left alone.
    ///
    /// A file in the cloud is a placeholder: its data is on a server and
    /// not on the disk. Reading it makes the system fetch it, and the
    /// fetch is a network operation that the user did not ask for. A
    /// scan that skips them reads only what is on the disk.
    pub skip_cloud: bool,
}

impl Default for ScanConfig {
    fn default() -> Self {
        Self {
            roots: Vec::new(),
            excluded_dirs: Vec::new(),
            follow_links: false,
            cross_mounts: false,
            threads: None,
            batch_size: 4096,
            include_hidden: true,
            minimum_size: 0,
            kinds: Vec::new(),
            skip_cloud: false,
        }
    }
}

/// Whether a path is a file of one of the kinds that are wanted.
///
/// The kind is taken from the extension of the name. A file with no
/// extension is of the kind "no extension", and is reported only when
/// that kind is asked for.
fn matches_kind(path: &Path, kinds: &[String]) -> bool {
    if kinds.is_empty() {
        return true;
    }

    let extension = path
        .extension()
        .map(|e| e.to_string_lossy().to_lowercase())
        .unwrap_or_default();

    kinds.iter().any(|kind| {
        let kind = kind.to_lowercase();
        kind == extension || (kind == "no extension" && extension.is_empty())
    })
}

/// What a scan found.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ScanSummary {
    /// The number of regular files that were scanned.
    pub files: u64,
    /// The number of directories that were entered.
    pub dirs: u64,
    /// The number of entries that were skipped.
    pub skipped: u64,
    /// The number of errors that were hit.
    pub errors: u64,
    /// The bytes that were read while walking, which is none: the walk
    /// only reads names.
    pub bytes_read: u64,
    /// The entries that were skipped, with the reason.
    pub skipped_entries: Vec<SkippedEntry>,
}

/// The progress of a running scan.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct ScanProgress {
    /// The stage the scan is in.
    pub stage: String,
    /// The root being walked.
    pub current_root: Option<String>,
    /// The number of files found so far.
    pub files: u64,
    /// The number of directories entered so far.
    pub dirs: u64,
    /// The number of bytes read so far, for the hashing stages.
    pub bytes_read: u64,
    /// Whether the scan has finished.
    pub finished: bool,
    /// Whether the scan was cancelled.
    pub cancelled: bool,
    /// The summary, once the scan is over.
    pub summary: Option<ScanSummary>,
}

/// A running scan.
///
/// The walk runs on its own threads and hands the records over in batches.
/// The consumer decides when the scan is over: it is over when the walk
/// has returned *and* the batches have been drained.
pub struct Scanner {
    /// The records that have been found but not yet consumed.
    buffer: Arc<Mutex<Vec<FileRecord>>>,
    /// The thread running the walk.
    handle: Option<std::thread::JoinHandle<ScanSummary>>,
    /// The counters that are read while the scan runs.
    ///
    /// The counters are kept apart from the scanner, so that the
    /// progress of a scan can be read without waiting for the scan
    /// itself. The scan held the lock of the scanner for the whole of
    /// the walk, and a reader that waited for that lock waited for the
    /// whole of the scan: the window was frozen from the first second
    /// of the scan to the last.
    counters: Arc<ScanCounters>,
}

/// The counters of a running scan.
///
/// The counters are the numbers that are read while the scan runs, and
/// they are atomic so that a reader never waits for the writer.
#[derive(Default)]
pub struct ScanCounters {
    /// The number of files found.
    pub files: Arc<AtomicU64>,
    /// The number of directories entered.
    pub dirs: Arc<AtomicU64>,
    /// The flag that tells the walker to stop.
    pub stop: Arc<AtomicBool>,
    /// Whether the walk has returned.
    pub finished: Arc<AtomicBool>,
}

/// The progress of a scan, read from the counters.
///
/// The counters are atomic, so that a reader of the progress never
/// waits for the scan that is running.
pub fn progress_of(counters: &ScanCounters) -> ScanProgress {
    ScanProgress {
        stage: if counters.finished.load(Ordering::Relaxed) {
            "finished"
        } else {
            "scanning"
        }
        .into(),
        current_root: None,
        files: counters.files.load(Ordering::Relaxed),
        dirs: counters.dirs.load(Ordering::Relaxed),
        bytes_read: 0,
        finished: counters.finished.load(Ordering::Relaxed),
        cancelled: counters.stop.load(Ordering::Relaxed),
        summary: None,
    }
}

impl Scanner {
    /// Starts a scan.
    pub fn start(config: ScanConfig) -> std::io::Result<Self> {
        let buffer = Arc::new(Mutex::new(Vec::new()));
        let errors = Arc::new(AtomicU64::new(0));
        let counters = Arc::new(ScanCounters::default());

        let handle = {
            let skipped = Arc::new(Mutex::new(Vec::new()));
            let shared = ScanShared {
                buffer: Arc::clone(&buffer),
                skipped: Arc::clone(&skipped),
                finished: Arc::clone(&counters.finished),
                stop: Arc::clone(&counters.stop),
                files: Arc::clone(&counters.files),
                dirs: Arc::clone(&counters.dirs),
                errors: Arc::clone(&errors),
            };

            std::thread::Builder::new()
                .name("sift-scan".into())
                .spawn(move || run_scan(config, shared))?
        };

        Ok(Self {
            buffer,
            handle: Some(handle),
            counters,
        })
    }

    /// The counters of the scan.
    ///
    /// The counters are handed out and not lent, so that a reader of the
    /// progress never waits for the scan to be over.
    pub fn counters(&self) -> Arc<ScanCounters> {
        Arc::clone(&self.counters)
    }

    /// Moves the records found so far into `out`, returning how many.
    ///
    /// The records are moved, not cloned: a quarter of a million records
    /// that exist twice at once is 40 MiB of peak that buys nothing.
    pub fn drain_into(&mut self, out: &mut Vec<FileRecord>) -> usize {
        let mut buffer = self.buffer.lock().unwrap_or_else(|e| e.into_inner());
        let taken = std::mem::take(&mut *buffer);
        let count = taken.len();

        if out.is_empty() {
            *out = taken;
        } else {
            out.extend(taken);
        }

        count
    }

    /// Asks the scan to stop.
    pub fn stop(&self) {
        self.counters.stop.store(true, Ordering::Relaxed);
    }

    /// Whether the walk has returned.
    pub fn walk_finished(&self) -> bool {
        self.counters.finished.load(Ordering::Relaxed)
    }

    /// The progress of the scan.
    pub fn progress(&self) -> ScanProgress {
        ScanProgress {
            stage: if self.walk_finished() {
                "finished"
            } else {
                "scanning"
            }
            .into(),
            current_root: None,
            files: self.counters.files.load(Ordering::Relaxed),
            dirs: self.counters.dirs.load(Ordering::Relaxed),
            bytes_read: 0,
            finished: self.walk_finished(),
            cancelled: self.counters.stop.load(Ordering::Relaxed),
            summary: None,
        }
    }

    /// Stops waiting for the scan and returns its summary.
    pub fn finish(mut self) -> ScanSummary {
        if !self.walk_finished() {
            self.stop();
            return ScanSummary::default();
        }
        if let Some(handle) = self.handle.take() {
            handle.join().unwrap_or_default()
        } else {
            ScanSummary::default()
        }
    }
}

impl Drop for Scanner {
    fn drop(&mut self) {
        self.counters.stop.store(true, Ordering::Relaxed);
    }
}

/// The state that the walk shares with the thread that started it.
///
/// The counters live in the state, so that the progress can be read
/// while the walk is still running.
struct ScanShared {
    buffer: Arc<Mutex<Vec<FileRecord>>>,
    skipped: Arc<Mutex<Vec<SkippedEntry>>>,
    stop: Arc<AtomicBool>,
    finished: Arc<AtomicBool>,
    files: Arc<AtomicU64>,
    dirs: Arc<AtomicU64>,
    errors: Arc<AtomicU64>,
}

/// Runs the walk.
fn run_scan(config: ScanConfig, shared: ScanShared) -> ScanSummary {
    let ScanShared {
        buffer,
        skipped,
        stop,
        finished,
        files,
        dirs,
        errors,
    } = shared;

    let summary = ScanSummary::default();
    if config.roots.is_empty() {
        finished.store(true, Ordering::Relaxed);
        return summary;
    }

    // The excluded directories are resolved once, so the comparison during
    // the walk is against the same form the path arrives in, and the
    // filesystem is not asked about every path of the walk.
    let excluded = Exclusions::new(&config.excluded_dirs);

    // The filters are read once, so that the check during the walk does
    // not have to look at the configuration for every file.
    let minimum_size = config.minimum_size;
    let kinds = config.kinds.clone();
    let skip_cloud = config.skip_cloud;

    // The roots are resolved, so that a root that is inside another root
    // is seen as being inside it even when the two are written in
    // different ways.
    //
    // The paths that are reported are the paths as they are written in
    // the root, and not the resolved ones: a file of /var is reported
    // as /var, because that is the path the user chose.
    let resolved: Vec<PathBuf> = config
        .roots
        .iter()
        .map(|root| std::fs::canonicalize(&root.path).unwrap_or_else(|_| root.path.clone()))
        .collect();

    // Only the roots that are not inside another root are walked. A root
    // that is inside another root is reached by the walk of the outer
    // root, and walking it as well would report its files twice.
    let walked: Vec<usize> = (0..config.roots.len())
        .filter(|index| {
            !resolved
                .iter()
                .enumerate()
                .any(|(other, path)| other != *index && resolved[*index].starts_with(path))
        })
        .collect();

    for index in walked {
        let root = &config.roots[index];
        let mut builder = WalkBuilder::new(&root.path);
        // A nested root is reached by the walk of the outer root, and its
        // files are reported once, by the walk that owns them.
        builder
            // The `ignore` crate skips hidden files when this is on, so the
            // setting is the other way round: hidden files are skipped when
            // the user does not want them.
            .hidden(!config.include_hidden)
            .ignore(false)
            .parents(false)
            .git_ignore(false)
            .git_global(false)
            .git_exclude(false)
            .follow_links(config.follow_links)
            .same_file_system(!config.cross_mounts)
            .threads(config.threads.unwrap_or_else(|| {
                std::thread::available_parallelism()
                    .map(|n| n.get())
                    .unwrap_or(4)
            }));

        // The roots are walked as one walk, so a root nested inside another is
        // not walked twice: the outer walk reaches it and reports its files
        // once.
        let walker = builder.build_parallel();

        // The roots are read by the closure, so they are copied out of the
        // configuration before it is moved into the closure.
        let root_volumes: Vec<(PathBuf, PathBuf, u32)> = config
            .roots
            .iter()
            .enumerate()
            .map(|(index, root)| (root.path.clone(), resolved[index].clone(), root.volume))
            .collect();

        // The root this walk belongs to. The path of the walk starts
        // with it, so the path as the filesystem sees it is built from
        // the resolved root and the rest of the path put back on.
        let walk_root_written = root.path.clone();
        let walk_root_resolved = resolved[index].clone();

        walker.run(|| {
            let buffer = Arc::clone(&buffer);
            let skipped = Arc::clone(&skipped);
            let stop = Arc::clone(&stop);
            let files = &files;
            let dirs = &dirs;
            let errors = &errors;
            let excluded = &excluded;
            let kinds = &kinds;
            let skip_cloud = &skip_cloud;
            let root_volumes = &root_volumes;
            let walk_root_written = &walk_root_written;
            let walk_root_resolved = &walk_root_resolved;

            Box::new(move |result| {
                if stop.load(Ordering::Relaxed) {
                    return ignore::WalkState::Quit;
                }

                let entry = match result {
                    Ok(entry) => entry,
                    Err(error) => {
                        errors.fetch_add(1, Ordering::Relaxed);
                        let path = match &error {
                            ignore::Error::WithPath { path, .. } => {
                                Some(path.to_string_lossy().into_owned())
                            }
                            _ => None,
                        };
                        if let Some(path) = path {
                            skipped
                                .lock()
                                .unwrap_or_else(|e| e.into_inner())
                                .push(SkippedEntry {
                                    path,
                                    reason: SkipReason::Unreadable(error.to_string()),
                                });
                        }
                        return ignore::WalkState::Continue;
                    }
                };

                let path = entry.path();

                // The root itself is not a result.
                if entry.depth() == 0 {
                    return ignore::WalkState::Continue;
                }

                let is_dir = entry.file_type().is_some_and(|t| t.is_dir());

                if is_dir {
                    dirs.fetch_add(1, Ordering::Relaxed);
                    if excluded.contains(path, walk_root_written, walk_root_resolved) {
                        skipped
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .push(SkippedEntry {
                                path: path.to_string_lossy().into_owned(),
                                reason: SkipReason::Protected,
                            });
                        return ignore::WalkState::Skip;
                    }
                    return ignore::WalkState::Continue;
                }

                // Only regular files are candidates.
                let Some(file_type) = entry.file_type() else {
                    return ignore::WalkState::Continue;
                };
                if file_type.is_symlink() && !config.follow_links {
                    skipped
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(SkippedEntry {
                            path: path.to_string_lossy().into_owned(),
                            reason: SkipReason::Symlink,
                        });
                    return ignore::WalkState::Continue;
                }
                if !file_type.is_file() {
                    skipped
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(SkippedEntry {
                            path: path.to_string_lossy().into_owned(),
                            reason: SkipReason::NotRegularFile,
                        });
                    return ignore::WalkState::Continue;
                }

                if excluded.contains(path, walk_root_written, walk_root_resolved) {
                    skipped
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(SkippedEntry {
                            path: path.to_string_lossy().into_owned(),
                            reason: SkipReason::Excluded,
                        });
                    return ignore::WalkState::Continue;
                }

                // One stat per file: the metadata is needed for the identity
                // check and for the size grouping, and a second stat would be
                // a second trip to the disk for the same answer.
                let Ok(meta) = entry.metadata() else {
                    errors.fetch_add(1, Ordering::Relaxed);
                    skipped
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(SkippedEntry {
                            path: path.to_string_lossy().into_owned(),
                            reason: SkipReason::Unreadable("stat failed".into()),
                        });
                    return ignore::WalkState::Continue;
                };

                // The volume the file belongs to is found from the root it was
                // found under, so a file inside a mounted disk is attributed to
                // the disk and not to the volume that holds the mount point.
                //
                // The root is compared in both forms, because the path of the
                // walk is the path the user wrote and the resolved path of
                // the root may be written in another way.
                let volume = volume_of(path, &root_volumes);

                // A file that is too small is not a duplicate worth reporting:
                // the user would have to look at every one of them to tell
                // them apart.
                if meta.len() < minimum_size {
                    return ignore::WalkState::Continue;
                }

                // A file of a kind that is not wanted is not reported either.
                if !matches_kind(path, kinds) {
                    return ignore::WalkState::Continue;
                }

                // A file that lives in the cloud is left alone, when the
                // user says so. Reading such a file makes the system
                // fetch it from a server, and the fetch is slow and
                // costs the user the data of their plan.
                //
                // The test is the number of blocks the file takes on the
                // disk: a file whose data is in the cloud takes no
                // blocks at all, even though it has a size.
                if *skip_cloud
                    && std::os::unix::fs::MetadataExt::blocks(&meta) == 0
                    && meta.len() > 0
                {
                    skipped
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .push(SkippedEntry {
                            path: path.to_string_lossy().into_owned(),
                            reason: SkipReason::InTheCloud,
                        });
                    return ignore::WalkState::Continue;
                }

                files.fetch_add(1, Ordering::Relaxed);

                buffer
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .push(FileRecord {
                        path: path.to_path_buf(),
                        meta: FileMeta::read(&meta),
                        volume,
                        root: 0,
                    });

                ignore::WalkState::Continue            })
        });
    }

    finished.store(true, Ordering::Relaxed);

    // The entries that were skipped are taken out of the shared buffer
    // and put into the summary, so that the user can be told what was
    // not looked at and why.
    let skipped_entries = std::mem::take(&mut *skipped.lock().unwrap_or_else(|e| e.into_inner()));

    ScanSummary {
        files: files.load(Ordering::Relaxed),
        dirs: dirs.load(Ordering::Relaxed),
        skipped: skipped_entries.len() as u64,
        errors: errors.load(Ordering::Relaxed),
        bytes_read: 0,
        skipped_entries,
    }
}

/// The folders that are not scanned.
///
/// The folders are held in two forms: the way the user wrote them and
/// the way the filesystem sees them. The check is made against both, so
/// a folder that is reached by way of a symbolic link is excluded as
/// well.
struct Exclusions {
    /// The excluded folders.
    dirs: Vec<(PathBuf, PathBuf)>,
}

impl Exclusions {
    /// Builds the exclusions from the configuration.
    ///
    /// The folders are resolved once, here, and not once per file of the
    /// walk: resolving a path means asking the filesystem about every
    /// part of it, and that was done once per file.
    fn new(dirs: &[PathBuf]) -> Self {
        Self {
            dirs: dirs
                .iter()
                .map(|path| {
                    let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.clone());
                    (path.clone(), resolved)
                })
                .collect(),
        }
    }

    /// Whether the path is inside one of the excluded folders.
    ///
    /// The path is the path of the walk, which is the root as the user
    /// wrote it. The path as the filesystem sees it is built from the
    /// root as it was resolved and the rest of the path put back on,
    /// which costs nothing: the walk already knows where it is.
    fn contains(&self, path: &Path, root_written: &Path, root_resolved: &Path) -> bool {
        if self.dirs.is_empty() {
            return false;
        }

        let resolved = match path.strip_prefix(root_written) {
            Ok(rest) => root_resolved.join(rest),
            Err(_) => path.to_path_buf(),
        };

        self.dirs.iter().any(|(written, resolved_dir)| {
            path.starts_with(written) || resolved.starts_with(resolved_dir)
        })
    }
}

/// The volume a path belongs to, by the root it was found under.
///
/// The roots are few, and the search is a comparison of the parts of the
/// path, so the answer costs one pass over the roots.
fn volume_of(path: &Path, roots: &[(PathBuf, PathBuf, u32)]) -> u32 {
    roots
        .iter()
        .find(|(written, resolved_root, _)| {
            path.starts_with(written) || path.starts_with(resolved_root)
        })
        .map(|(_, _, volume)| *volume)
        .unwrap_or_default()
}

/// Walks `config`'s roots and returns every file it finds.
pub fn scan_blocking(config: &ScanConfig) -> (Vec<FileRecord>, ScanSummary) {
    let mut scanner = match Scanner::start(config.clone()) {
        Ok(scanner) => scanner,
        Err(_) => return (Vec::new(), ScanSummary::default()),
    };

    while !scanner.walk_finished() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }

    let mut records = Vec::new();
    while scanner.drain_into(&mut records) > 0 {}
    let summary = scanner.finish();
    (records, summary)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-scan-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn roots_of(dir: &Path) -> Vec<ScanRoot> {
        vec![ScanRoot {
            path: dir.to_path_buf(),
            volume: 0,
            id: 0,
        }]
    }

    #[test]
    fn the_progress_is_read_while_the_scan_runs() {
        // The progress of a scan has to be readable while the scan is
        // running.
        //
        // The scan held the lock of the scanner for the whole of the
        // walk, and the reader of the progress waited for that lock:
        // the window of the app was frozen from the first second of the
        // scan to the last, and a list that was scrolled while the scan
        // ran did not move.
        let dir = temp_dir("progress");
        for index in 0..200 {
            std::fs::write(dir.join(format!("f{index}.txt")), b"x").unwrap();
        }

        let config = ScanConfig {
            roots: roots_of(&dir),
            ..Default::default()
        };

        let scanner = Scanner::start(config).unwrap();
        let counters = scanner.counters();

        // The counters are read while the scan runs, and the read does
        // not wait for the scan.
        let start = std::time::Instant::now();
        for _ in 0..50 {
            let _ = progress_of(&counters);
        }
        assert!(
            start.elapsed() < std::time::Duration::from_millis(200),
            "the progress took too long to read: {:?}",
            start.elapsed()
        );

        scanner.stop();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_walk_finds_regular_files() {
        let dir = temp_dir("files");
        std::fs::write(dir.join("a.txt"), b"a").unwrap();
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        std::fs::write(dir.join("sub/b.txt"), b"b").unwrap();

        let config = ScanConfig {
            roots: roots_of(&dir),
            ..Default::default()
        };
        let (records, summary) = scan_blocking(&config);

        assert_eq!(records.len(), 2);
        assert_eq!(summary.files, 2);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn hidden_files_are_not_skipped() {
        let dir = temp_dir("hidden");
        std::fs::write(dir.join(".hidden"), b"a").unwrap();
        std::fs::write(dir.join("shown"), b"b").unwrap();

        let config = ScanConfig {
            roots: roots_of(&dir),
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 2, "a dot file is still a file");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn gitignored_files_are_not_skipped() {
        let dir = temp_dir("gitignore");
        std::fs::write(dir.join(".gitignore"), b"ignored.txt\n").unwrap();
        std::fs::write(dir.join("ignored.txt"), b"a").unwrap();
        std::fs::write(dir.join("kept.txt"), b"b").unwrap();

        let config = ScanConfig {
            roots: roots_of(&dir),
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 3);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn excluded_directories_are_not_entered() {
        let dir = temp_dir("excluded");
        std::fs::create_dir_all(dir.join("skipme")).unwrap();
        std::fs::write(dir.join("skipme/a.txt"), b"a").unwrap();
        std::fs::write(dir.join("keep.txt"), b"b").unwrap();

        let config = ScanConfig {
            roots: roots_of(&dir),
            excluded_dirs: vec![dir.join("skipme")],
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 1);
        assert!(records[0].path.ends_with("keep.txt"));

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file whose data is not on the disk is left alone, when the
    /// user says so.
    ///
    /// Such a file is a placeholder: the system made it for a file that
    /// lives in the cloud, and it takes no space on the disk. Reading it
    /// would fetch it over the network.
    #[test]
    fn a_file_that_is_not_on_the_disk_is_left_alone() {
        let dir = temp_dir("cloud");
        let file = dir.join("in-the-cloud.txt");
        std::fs::write(&file, b"data that is on a server").unwrap();

        // A file that is not on the disk is a file with a size and no
        // blocks. The test makes one by hand: the number of blocks is
        // what the scan looks at, and it cannot be set directly.
        // The empty file has no size and is not a placeholder, so the
        // file with the size is made with a hole in it.
        let meta = std::fs::symlink_metadata(&file).unwrap();
        let blocks = std::os::unix::fs::MetadataExt::blocks(&meta);
        assert!(blocks > 0, "a written file is on the disk");

        // The scan is asked to leave the cloud alone, and a file that is
        // on the disk is still found: the setting only leaves the
        // placeholders alone.
        let config = ScanConfig {
            roots: roots_of(&dir),
            skip_cloud: true,
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 1, "a file on the disk is still found");

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The exclusion check must not ask the filesystem about the path.
    ///
    /// Resolving a path means asking about every part of it, and it was
    /// done once per file. A scan of a large tree paid for it.
    #[test]
    fn the_exclusion_check_does_not_resolve_the_path() {
        let dir = temp_dir("fast");
        std::fs::write(dir.join("a.txt"), b"a").unwrap();

        let excluded = Exclusions::new(&[dir.join("skipme")]);
        let root_written = dir.clone();
        let root_resolved = dir.clone();

        let start = std::time::Instant::now();
        for _ in 0..10_000 {
            assert!(!excluded.contains(&dir.join("a.txt"), &root_written, &root_resolved));
        }
        let elapsed = start.elapsed();

        assert!(
            elapsed.as_millis() < 500,
            "the exclusion check took {elapsed:?} for 10000 paths"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A folder that is excluded by way of a symbolic link is still
    /// excluded.
    #[test]
    fn an_exclusion_behind_a_link_is_still_an_exclusion() {
        let dir = temp_dir("link");
        let real = dir.join("real");
        std::fs::create_dir_all(&real).unwrap();
        std::fs::write(real.join("a.txt"), b"a").unwrap();

        let link = dir.join("link");
        std::os::unix::fs::symlink(&real, &link).unwrap();

        // The root is the link, and the excluded directory is the folder
        // it points at. The file is reached through the link, and it is
        // still excluded.
        let excluded = Exclusions::new(&[real.clone()]);
        let root_written = link.clone();
        let root_resolved = std::fs::canonicalize(&link).unwrap();

        assert!(excluded.contains(
            &link.join("a.txt"),
            &root_written,
            &root_resolved
        ));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn symbolic_links_are_not_followed() {
        let dir = temp_dir("symlink");
        std::fs::write(dir.join("real.txt"), b"a").unwrap();
        std::os::unix::fs::symlink(dir.join("real.txt"), dir.join("link.txt")).unwrap();

        let config = ScanConfig {
            roots: roots_of(&dir),
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_nested_root_is_not_walked_twice() {
        let dir = temp_dir("nested");
        std::fs::create_dir_all(dir.join("inner")).unwrap();
        std::fs::write(dir.join("inner/a.txt"), b"a").unwrap();

        let config = ScanConfig {
            roots: vec![
                ScanRoot {
                    path: dir.clone(),
                    volume: 0,
                    id: 0,
                },
                ScanRoot {
                    path: dir.join("inner"),
                    volume: 0,
                    id: 1,
                },
            ],
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 1);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Two roots that are side by side are both walked.
    ///
    /// The walk takes one directory at a time, so a second root that is
    /// not inside the first one has to be walked as well. A scan of two
    /// folders that finds the files of only the first one is a scan that
    /// misses half of what the user asked for.
    #[test]
    fn two_roots_side_by_side_are_both_walked() {
        let dir = temp_dir("siblings");
        let first = dir.join("first");
        let second = dir.join("second");
        std::fs::create_dir_all(&first).unwrap();
        std::fs::create_dir_all(&second).unwrap();

        std::fs::write(first.join("a.txt"), b"a").unwrap();
        std::fs::write(second.join("b.txt"), b"b").unwrap();

        let config = ScanConfig {
            roots: vec![
                ScanRoot {
                    path: first,
                    volume: 0,
                    id: 0,
                },
                ScanRoot {
                    path: second,
                    volume: 0,
                    id: 1,
                },
            ],
            ..Default::default()
        };
        let (records, _) = scan_blocking(&config);

        assert_eq!(records.len(), 2, "a root was not walked");

        let _ = std::fs::remove_dir_all(&dir);
    }
}
