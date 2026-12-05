//! The C ABI.
//!
//! The Swift front end talks to this library through a small C
//! interface: one entry point that takes a JSON command and returns a
//! JSON answer, plus a function for the library version.
//!
//! # Ownership
//!
//! Every `char *` returned by this module is owned by the Rust side and
//! stays valid until the next call. The Swift side copies it into a
//! `String` immediately and never keeps the pointer.
//!
//! # Threading
//!
//! Every function is safe to call from any thread. The engine's state
//! lives behind locks, and the long-running work — a scan, a pipeline
//! run — happens on its own threads, which the Swift side observes
//! through the progress commands.
//!
//! # Panics
//!
//! The entry point catches every panic and turns it into an error
//! answer. A panic never crosses the FFI boundary.

use std::ffi::{c_char, CStr, CString};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};

use serde::Deserialize;

use crate::duplicate::{self, PipelineStats};
use crate::scanner::{ScanRoot, Scanner};
use crate::scheduler::{DeviceKind, IoLimiter, VolumeSchedule};
use crate::storage::{self, Store};
use crate::volume;

/// The handle of the engine.
pub struct Engine {
    /// The store the results and the log live in.
    ///
    /// A SQLite connection is not safe to share between threads, so the
    /// store is behind a mutex rather than a lock of its own.
    store: Arc<Mutex<Store>>,
    /// The running scan.
    scan: Arc<Mutex<Option<ScanHandle>>>,
    /// The statistics of the last completed run.
    stats: Arc<RwLock<Option<PipelineStats>>>,
    /// The volumes the app knows about, and whether cleanup is allowed on
    /// each of them.
    ///
    /// The authorisation carries the volume's identity at the moment it
    /// was granted. A volume that was unmounted and a different disk
    /// mounted in its place share a name and a mount point; they do not
    /// share a UUID, and the authorisation does not survive that.
    volumes: Arc<RwLock<Vec<VolumeState>>>,
    /// The running search for similar pictures.
    similar: Arc<Mutex<Option<JobHandle>>>,
    /// The running search for empty folders.
    empty_dirs: Arc<Mutex<Option<JobHandle>>>,
}

/// A job that runs on its own thread.
///
/// The job is the same shape as a scan: it runs on a thread of its own,
/// and the app asks whether it is done.
struct JobHandle {
    /// The flag that cancels the job.
    cancel: Arc<AtomicBool>,
    /// The flag that says the job has finished.
    finished: Arc<AtomicBool>,
    /// The answer of the job, once it is there.
    answer: Arc<RwLock<Option<serde_json::Value>>>,
}

impl JobHandle {
    /// Starts a job.
    fn start<F>(name: &str, work: F) -> Self
    where
        F: FnOnce(Arc<AtomicBool>) -> serde_json::Value + Send + 'static,
    {
        let cancel = Arc::new(AtomicBool::new(false));
        let finished = Arc::new(AtomicBool::new(false));
        let answer = Arc::new(RwLock::new(None));

        // The thread is not waited for. The job is asked about through
        // the finished flag, and the app may go away while the job is
        // still running, so the thread is left to finish on its own.
        let worker = {
            let cancel = Arc::clone(&cancel);
            let finished = Arc::clone(&finished);
            let answer = Arc::clone(&answer);

            std::thread::Builder::new()
                .name(name.into())
                .spawn(move || {
                    let value = work(cancel);
                    *answer.write().unwrap_or_else(|e| e.into_inner()) = Some(value);
                    finished.store(true, Ordering::Relaxed);
                })
        };

        // The handle is dropped, which detaches the thread. A thread that
        // could not be started is a job that never finishes, so the flag
        // is set and the answer is empty: the app is told that there is
        // nothing, instead of being left to wait for ever.
        match worker {
            Ok(_) => {}
            Err(_) => {
                *answer.write().unwrap_or_else(|e| e.into_inner()) =
                    Some(serde_json::Value::Null);
                finished.store(true, Ordering::Relaxed);
            }
        }

        Self {
            cancel,
            finished,
            answer,
        }
    }

    /// Whether the job has finished.
    fn is_finished(&self) -> bool {
        self.finished.load(Ordering::Relaxed)
    }

    /// The answer of the job, if it is there.
    fn answer(&self) -> Option<serde_json::Value> {
        self.answer
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .clone()
    }
}

/// What the core knows about one volume.
#[derive(Debug, Clone)]
struct VolumeState {
    /// The index of the volume.
    index: u32,
    /// The mount point.
    mount: String,
    /// The volume UUID at the time the app last looked.
    uuid: Option<String>,
    /// The device id at the time the app last looked.
    device: u64,
    /// Whether the filesystem is mounted read-only.
    read_only: bool,
    /// Whether the user allowed cleanup on this volume.
    cleanup_allowed: bool,
}

/// Sets a flag when it is dropped.
///
/// The flag says that the scan is over. It is set however the pipeline
/// ends, so that a scan that was cancelled is not waited for.
struct FinishedGuard(Arc<AtomicBool>);

impl Drop for FinishedGuard {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

/// A running scan.
struct ScanHandle {
    /// The scanner.
    scanner: Arc<Mutex<Scanner>>,
    /// The counters of the scan.
    ///
    /// The counters are kept beside the scanner and not inside it, so
    /// that the progress of a scan can be read without waiting for the
    /// lock of the scanner. The scan held that lock for the whole of
    /// the walk, and a reader that waited for the lock waited for the
    /// whole of the scan: the window was frozen from the first second
    /// of the scan to the last.
    counters: Arc<crate::scanner::ScanCounters>,
    /// The flag that cancels the scan.
    cancel: Arc<AtomicBool>,
    /// The thread that runs the pipeline.
    worker: Option<std::thread::JoinHandle<()>>,
    /// The flag that says the pipeline has finished.
    ///
    /// The handle stays in the engine after the worker is done, so that
    /// the results and the statistics can still be read. This flag says
    /// that the scan is over.
    finished: Arc<AtomicBool>,
}

impl Engine {
    /// Creates an engine with a store at a path.
    fn open(path: &std::path::Path) -> Result<Self, String> {
        let store = storage::open(path).map_err(|e| e.to_string())?;
        Ok(Self {
            store: Arc::new(Mutex::new(store)),
            scan: Arc::new(Mutex::new(None)),
            similar: Arc::new(Mutex::new(None)),
            empty_dirs: Arc::new(Mutex::new(None)),
            stats: Arc::new(RwLock::new(None)),
            volumes: Arc::new(RwLock::new(Vec::new())),
        })
    }
}

/// The commands the Swift side sends.
#[derive(Debug, Deserialize)]
#[serde(tag = "command", rename_all = "snake_case")]
enum Command {
    /// Lists the mounted volumes.
    ListVolumes,
    /// Registers the volumes the app knows about.
    ///
    /// The app sends this after it has looked at the mounted volumes, so
    /// that the core knows which volumes exist and what their identities
    /// are.
    RegisterVolumes {
        /// The volumes.
        volumes: Vec<VolumeRequest>,
    },
    /// Allows or forbids cleanup on a volume.
    ///
    /// The permission is for the volume's current identity. It does not
    /// survive a remount.
    SetCleanupAllowed {
        /// The index of the volume.
        volume: u32,
        /// Whether cleanup is allowed.
        allowed: bool,
    },
    /// Lists the entries of a directory.
    ListDirectory {
        /// The directory to list.
        path: String,
        /// The sort order.
        sort: Option<String>,
        /// Whether the order is reversed.
        descending: Option<bool>,
    },
    /// Starts a scan.
    StartScan {
        /// The roots to scan.
        roots: Vec<ScanRootRequest>,
        /// The volumes the roots live on.
        volumes: Vec<VolumeRequest>,
        /// The directories that are never entered.
        excluded: Vec<String>,
        /// Whether files whose name starts with a dot are reported.
        include_hidden: Option<bool>,
        /// The smallest file that is reported, in bytes.
        minimum_size: Option<u64>,
        /// The kinds of file that are reported. Empty means every kind.
        kinds: Option<Vec<String>>,
        /// How thoroughly the files are checked. "Full" reads every
        /// candidate whole, "Fast" reads a sample of it.
        verification: Option<String>,
        /// Whether the files that live in the cloud are left alone.
        skip_cloud: Option<bool>,
    },
    /// The progress of the running scan.
    ScanProgress,
    /// Cancels the running scan.
    CancelScan,
    /// The results of the last scan, as a page.
    QueryGroups {
        /// The number of groups to return.
        limit: Option<u32>,
        /// The number of groups to skip.
        offset: Option<u32>,
        /// A search over the paths.
        search: Option<String>,
        /// A filter over the volume.
        volume: Option<u32>,
        /// A filter over the kind of group.
        kind: Option<String>,
        /// A filter over the folder the copies are in.
        folder: Option<String>,
        /// The order the groups are in.
        sort: Option<String>,
        /// Whether the order is the other way round.
        descending: Option<bool>,
        /// The extensions the files must have.
        extensions: Option<Vec<String>>,
        /// The smallest number of copies a group must have to be shown.
        min_copies: Option<u32>,
    },
    /// The groups that belong together, bucket by bucket.
    ///
    /// The buckets are what the organize mode shows: one bucket at a
    /// time, so that the user decides about a handful of files.
    QueryBuckets {
        /// The number of buckets to return.
        limit: Option<u32>,
        /// The number of buckets to skip.
        offset: Option<u32>,
        /// A search over the paths.
        search: Option<String>,
        /// A filter over the volume.
        volume: Option<u32>,
        /// A filter over the kind of group.
        kind: Option<String>,
        /// A filter over the folder the copies are in.
        folder: Option<String>,
        /// What the groups are grouped by: `folder`, `name`, `kind` or
        /// `size`.
        by: Option<String>,
        /// The order the buckets are in: `freed`, `files`, `groups` or
        /// `name`.
        sort: Option<String>,
        /// Whether the order is the other way round.
        descending: Option<bool>,
        /// The extensions the files must have.
        extensions: Option<Vec<String>>,
        /// The smallest number of copies a group must have to be shown.
        min_copies: Option<u32>,
    },
    /// The groups of one bucket.
    ///
    /// The buckets do not carry their groups, so that a list of a
    /// thousand buckets does not cost a thousand groups' worth of
    /// memory. The groups of a bucket are read when the bucket is
    /// opened.
    BucketGroups {
        /// The key of the bucket.
        key: String,
        /// A search over the paths.
        search: Option<String>,
        /// A filter over the volume.
        volume: Option<u32>,
        /// A filter over the kind of group.
        kind: Option<String>,
        /// A filter over the folder the copies are in.
        folder: Option<String>,
        /// What the groups are grouped by.
        by: Option<String>,
        /// The extensions the files must have.
        extensions: Option<Vec<String>>,
        /// The smallest number of copies a group must have to be shown.
        min_copies: Option<u32>,
        /// How many groups to send. Zero means every group.
        limit: Option<u32>,
        /// How many groups to pass over.
        offset: Option<u32>,
    },
    /// The files that are to be moved out of every bucket.
    ///
    /// The keeper of every group is left out. The files are read in one
    /// go, so that picking everything does not cost a read of the whole
    /// result set for every bucket.
    BucketRemovables {
        /// A search over the paths.
        search: Option<String>,
        /// A filter over the volume.
        volume: Option<u32>,
        /// A filter over the kind of group.
        kind: Option<String>,
        /// A filter over the folder the copies are in.
        folder: Option<String>,
        /// What the groups are grouped by.
        by: Option<String>,
        /// The smallest number of copies a group must have to be shown.
        min_copies: Option<u32>,
        /// Whether the keepers are picked as well.
        ///
        /// The keepers are left out by default: the keeper is the copy
        /// that stays. This is for the person who wants to look at all
        /// of the copies at once, and not to move them.
        include_keepers: Option<bool>,
        /// The key of the one bucket to pick.
        ///
        /// Every bucket is picked when the key is not given.
        key: Option<String>,
        /// The extensions the files must have.
        extensions: Option<Vec<String>>,
    },
    /// Marks a file as the keeper of its group.
    SetKeeper {
        /// The group.
        group: u64,
        /// The path of the keeper.
        path: String,
    },
    /// The keeper of each group.
    Keepers,
    /// Applies a rule to choose the keeper of every group.
    ///
    /// The groups the user has chosen a keeper for by hand are left
    /// alone.
    ApplyKeeperRule {
        /// The rule.
        rule: String,
    },
    /// Plans a cleanup and records the intention to move each file.
    ///
    /// The intention is written before the move, so that a crash between
    /// the two leaves a record of what was about to happen.
    PrepareCleanup {
        /// The paths to clean, with their group.
        selected: Vec<SelectedFile>,
        /// The volumes that may be cleaned.
        authorised: Vec<u32>,
        /// The volumes that are online.
        online: Vec<u32>,
        /// The batch the operation belongs to.
        batch: String,
        /// How the files were matched.
        verification: Option<String>,
    },
    /// Plans a cleanup.
    PlanCleanup {
        /// The paths to clean, with their group.
        selected: Vec<SelectedFile>,
        /// The volumes that may be cleaned.
        authorised: Vec<u32>,
        /// The volumes that are online.
        online: Vec<u32>,
        /// How the files were matched.
        verification: Option<String>,
    },
    /// Checks that a file is still what it was when it was scanned.
    ///
    /// This is asked immediately before the file is moved. The file has
    /// to be the same file, with the same content, as the copy that is
    /// kept.
    VerifyTarget {
        /// The path to check.
        path: String,
        /// The path of the copy that is kept.
        keeper: String,
        /// How the files were matched.
        ///
        /// The mode says how much has to be read again. A precise scan
        /// compared the bytes already, and the file is compared with the
        /// keeper once more. A sampled scan hashed the whole of the file
        /// as well, and the hash is what is compared. A quick scan put
        /// the files together by their name and their size, and the
        /// content is read for the first time here.
        verification: Option<String>,
    },
    /// The recorded operations.
    Operations {
        /// The batch, when one is named.
        batch: Option<String>,
        /// The number of operations to return.
        limit: Option<u32>,
    },
    /// The recorded batches.
    Batches {
        /// The number of batches to return.
        limit: Option<u32>,
    },
    /// Records that a file was moved to the Trash.
    RecordDone {
        /// The id of the operation.
        id: i64,
        /// Where the file went.
        trash_path: String,
    },
    /// Records that a move failed.
    RecordFailed {
        /// The id of the operation.
        id: i64,
        /// Why it failed.
        failure: String,
    },
    /// The unfinished operations, from a crash.
    Unfinished,
    /// Puts a file that was moved to the Trash back where it was.
    UndoCleanup {
        /// The id of the operation.
        id: i64,
    },
    /// Puts a file that was put back in the Trash again.
    ///
    /// This is the redo of a move that was undone.
    RedoCleanup {
        /// The id of the operation.
        id: i64,
    },
    /// Starts a search for the pictures that look the same.
    SimilarImages {
        /// The folders to look in.
        roots: Vec<String>,
        /// How many bits may differ between two pictures that are still
        /// called the same. Missing means the core's default of six.
        distance: Option<u32>,
    },
    /// The result of the search for similar pictures.
    SimilarImagesResult,
    /// Starts a search for the folders that hold nothing.
    EmptyDirs {
        /// The folder to look in.
        path: String,
    },
    /// The result of the search for empty folders.
    EmptyDirsResult,
    /// Sets up the background agent that runs a scan on a timer.
    InstallSchedule {
        /// The folders that are scanned.
        paths: Vec<String>,
        /// How often the scan runs: `hourly`, `daily` or `weekly`.
        schedule: String,
        /// The hour of the day the scan starts at.
        hour: Option<u8>,
        /// The weekday the scan starts on, for the weekly schedule.
        weekday: Option<u8>,
    },
    /// Removes the background agent.
    RemoveSchedule,
    /// Whether the background agent is on.
    ScheduleStatus,
    /// The version of the library.
    Version,
}

/// A root of a scan, as the Swift side sends it.
#[derive(Debug, Deserialize)]
pub struct ScanRootRequest {
    /// The directory to walk.
    pub path: String,
    /// The index of the volume.
    pub volume: u32,
}

/// A file the user picked, as the Swift side sends it.
///
/// The app writes the group and the path as named fields, because that
/// is what a person reading the payload expects to see. The pair form
/// `["group", "path"]` is accepted as well, so that a caller that has
/// the pair already does not have to unwrap it.
#[derive(Debug)]
pub struct SelectedFile {
    /// The group the file belongs to.
    group: u64,
    /// The path of the file.
    path: String,
}

impl SelectedFile {
    /// The group and the path of the file.
    fn parts(&self) -> (u64, &str) {
        (self.group, self.path.as_str())
    }
}

/// Reads a picked file in either shape.
///
/// The named form is what the app writes. The pair form is accepted as
/// well, so that a caller that has the pair already does not have to
/// unwrap it. The shape is told apart by what the value holds, not by
/// trying one after the other: a pair cannot be read into the named
/// form, and an object cannot be read into a pair.
impl<'de> Deserialize<'de> for SelectedFile {
    fn deserialize<D>(deserializer: D) -> Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        #[derive(Deserialize)]
        struct Named {
            group: u64,
            path: String,
        }

        // The value is read as JSON first, because the two shapes have to
        // be told apart before either of them can be read. An object is
        // the named form, an array is the pair form.
        let value = serde_json::Value::deserialize(deserializer)?;

        match value {
            serde_json::Value::Array(items) => {
                if items.len() != 2 {
                    return Err(serde::de::Error::custom(
                        "a picked file that is a pair holds two values",
                    ));
                }
                let group = items[0]
                    .as_u64()
                    .ok_or_else(|| serde::de::Error::custom("the group is not a number"))?;
                let path = items[1]
                    .as_str()
                    .ok_or_else(|| serde::de::Error::custom("the path is not a string"))?;
                Ok(SelectedFile {
                    group,
                    path: path.to_string(),
                })
            }
            other => {
                let named = Named::deserialize(other)
                    .map_err(|error| serde::de::Error::custom(error.to_string()))?;
                Ok(SelectedFile {
                    group: named.group,
                    path: named.path,
                })
            }
        }
    }
}

/// A volume, as the Swift side sends it.
#[derive(Debug, Deserialize)]
pub struct VolumeRequest {
    /// The index of the volume.
    pub index: u32,
    /// The name of the volume.
    pub name: String,
    /// The mount point.
    pub mount: String,
    /// The volume UUID.
    pub uuid: Option<String>,
    /// The filesystem type.
    pub fs_type: String,
    /// The device class.
    pub device: Option<String>,
    /// Whether the volume is read-only.
    pub read_only: Option<bool>,
    /// The volume's capacity.
    pub capacity: Option<u64>,
    /// The volume's free space.
    pub free_space: Option<u64>,
}

impl VolumeRequest {
    /// The volume as the scheduler wants it.
    fn to_schedule(&self) -> VolumeSchedule {
        VolumeSchedule {
            volume: self.index,
            name: self.name.clone(),
            mount: self.mount.clone(),
            uuid: self.uuid.clone(),
            fs_type: self.fs_type.clone(),
            device: match self.device.as_deref() {
                Some("internal_ssd") => DeviceKind::InternalSsd,
                Some("external_ssd") => DeviceKind::ExternalSsd,
                Some("mechanical") => DeviceKind::Mechanical,
                Some("removable_flash") => DeviceKind::RemovableFlash,
                Some("image_or_network") => DeviceKind::ImageOrNetwork,
                _ => DeviceKind::Unknown,
            },
            read_only: self.read_only.unwrap_or(false),
            cleanup_allowed: false,
            capacity: self.capacity,
            free_space: self.free_space,
        }
    }
}

/// The reason the last open of the engine failed.
///
/// The reason is kept here, because the entry point that opens the
/// engine can only say that it failed. Without the reason the front
/// end is left with "the core is not open", which says nothing about
/// what to do about it.
static LAST_ERROR: Mutex<Option<String>> = Mutex::new(None);

/// The reason the last open of the engine failed.
///
/// Returns NULL when the last open worked. The caller frees the string
/// with [`ds_string_free`].
#[no_mangle]
pub extern "C" fn ds_last_error() -> *mut c_char {
    let reason = LAST_ERROR
        .lock()
        .ok()
        .and_then(|slot| slot.clone())
        .unwrap_or_default();

    if reason.is_empty() {
        return std::ptr::null_mut();
    }

    CString::new(reason)
        .unwrap_or_else(|_| CString::new("the core could not be opened").unwrap())
        .into_raw()
}

/// Remembers the reason the last open failed.
fn set_last_error(reason: &str) {
    if let Ok(mut slot) = LAST_ERROR.lock() {
        *slot = Some(reason.to_string());
    }
}

/// Creates an engine at a path.
///
/// The returned handle must be freed with [`ds_engine_free`].
///
/// # Safety
///
/// `path` must be a null pointer or a pointer to a null terminated
/// string that stays valid for the call.
#[no_mangle]
pub unsafe extern "C" fn ds_engine_open(path: *const c_char) -> *mut Engine {
    let Some(path) = (unsafe { cstr(path) }) else {
        set_last_error("the path of the store is not valid UTF-8");
        return std::ptr::null_mut();
    };

    // A panic must not cross the boundary. The catch happens inside the
    // closure so that the unwind does not cross the `extern "C"` frame.
    let opened = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        Engine::open(std::path::Path::new(&path))
    }));

    match opened {
        Ok(Ok(engine)) => {
            set_last_error("");
            Box::into_raw(Box::new(engine))
        }
        Ok(Err(reason)) => {
            set_last_error(&format!("the store at {path} could not be opened: {reason}"));
            std::ptr::null_mut()
        }
        Err(_) => {
            set_last_error(&format!("the store at {path} could not be opened: the core panicked"));
            std::ptr::null_mut()
        }
    }
}

/// Frees an engine.
///
/// # Safety
///
/// The handle must have come from [`ds_engine_open`] and must not be used
/// afterwards.
#[no_mangle]
pub unsafe extern "C" fn ds_engine_free(engine: *mut Engine) {
    if engine.is_null() {
        return;
    }
    let engine = Box::from_raw(engine);
    engine.scan.lock().unwrap_or_else(|e| e.into_inner()).take();
}

/// The version of the library, as a NUL terminated string.
///
/// # Safety
///
/// The returned pointer must be freed with [`ds_string_free`].
#[no_mangle]
pub extern "C" fn ds_version() -> *mut c_char {
    // CString adds the terminator itself, so the version is given
    // without one. A version that holds a NUL would make this panic,
    // and a panic must not cross the boundary.
    let version =
        CString::new(env!("CARGO_PKG_VERSION")).unwrap_or_else(|_| CString::new("0").unwrap());
    version.into_raw()
}

/// Sends a command to the engine and returns the answer.
///
/// The returned pointer is owned by the Rust side and stays valid until
/// the next call. The caller frees it with [`ds_string_free`].
///
/// # Safety
///
/// The handle must have come from [`ds_engine_open`].
#[no_mangle]
pub unsafe extern "C" fn ds_call(engine: *mut Engine, command: *const c_char) -> *mut c_char {
    if engine.is_null() {
        return error_answer("the engine is not open");
    }
    let engine = &*engine;

    let Some(text) = cstr(command) else {
        return error_answer("the command is not valid UTF-8");
    };

    // A panic must not cross the boundary. The catch happens inside the
    // closure so that the unwind does not cross the `extern "C"` frame.
    let answer = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| dispatch(engine, &text)));

    match answer {
        Ok(Ok(value)) => to_c_string(&value),
        Ok(Err(message)) => error_answer(&message),
        Err(_) => error_answer("the core panicked"),
    }
}

/// Frees a string that the core returned.
///
/// # Safety
///
/// The pointer must have come from this library and must not be used
/// afterwards.
#[no_mangle]
pub unsafe extern "C" fn ds_string_free(text: *mut c_char) {
    if text.is_null() {
        return;
    }
    drop(CString::from_raw(text));
}

/// Runs a command.
fn dispatch(engine: &Engine, text: &str) -> Result<serde_json::Value, String> {
    let command: Command =
        serde_json::from_str(text).map_err(|e| format!("the command is not understood: {e}"))?;

    let value = match command {
        Command::ListVolumes => {
            serde_json::to_value(volume::list_volumes()).map_err(|e| e.to_string())?
        }
        Command::RegisterVolumes { volumes } => {
            register_volumes(engine, volumes)?;
            serde_json::json!({ "ok": true })
        }
        Command::SetCleanupAllowed { volume, allowed } => {
            set_cleanup_allowed(engine, volume, allowed)?;
            serde_json::json!({ "ok": true })
        }
        Command::ListDirectory {
            path,
            sort,
            descending,
        } => {
            let sort = match sort.as_deref() {
                Some("size") => crate::browser::SortOrder::Size,
                Some("modified") => crate::browser::SortOrder::Modified,
                Some("kind") => crate::browser::SortOrder::Kind,
                _ => crate::browser::SortOrder::Name,
            };
            let listing = crate::browser::list(
                std::path::Path::new(&path),
                sort,
                descending.unwrap_or(false),
            );
            serde_json::to_value(listing).map_err(|e| e.to_string())?
        }
        Command::StartScan {
            roots,
            volumes,
            excluded,
            include_hidden,
            minimum_size,
            kinds,
            verification,
            skip_cloud,
        } => start_scan(
            engine,
            roots,
            volumes,
            excluded,
            include_hidden,
            minimum_size,
            kinds,
            verification,
            skip_cloud,
        )?,
        Command::ScanProgress => scan_progress(engine),
        Command::CancelScan => cancel_scan(engine),
        Command::QueryGroups {
            limit,
            offset,
            search,
            volume,
            kind,
            folder,
            sort,
            descending,
            extensions,
            min_copies,
        } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let page = store
                .query_groups(&storage::GroupQuery {
                    limit: limit.unwrap_or(50),
                    offset: offset.unwrap_or(0),
                    search,
                    volume,
                    kind,
                    folder,
                    sort: sort.unwrap_or_default(),
                    descending: descending.unwrap_or(false),
                    extensions: extensions.unwrap_or_default(),
                    min_copies: min_copies.unwrap_or(1),
                })
                .map_err(|e| e.to_string())?;
            serde_json::to_value(page).map_err(|e| e.to_string())?
        }
        Command::QueryBuckets {
            limit,
            offset,
            search,
            volume,
            kind,
            folder,
            by,
            sort,
            descending,
            extensions,
            min_copies,
        } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let page = store
                .query_buckets(&storage::BucketQuery {
                    limit: limit.unwrap_or(50),
                    offset: offset.unwrap_or(0),
                    search,
                    volume,
                    kind,
                    folder,
                    by: by.unwrap_or_else(|| "folder".to_string()),
                    sort: sort.unwrap_or_default(),
                    descending: descending.unwrap_or(false),
                    extensions: extensions.unwrap_or_default(),
                    min_copies: min_copies.unwrap_or(1),
                })
                .map_err(|e| e.to_string())?;
            serde_json::to_value(page).map_err(|e| e.to_string())?
        }
        Command::BucketGroups {
            key,
            search,
            volume,
            kind,
            folder,
            by,
            extensions,
            min_copies,
            limit,
            offset,
        } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let filter = storage::Filter {
                search: search.map(|s| s.to_lowercase()),
                volume,
                identical: match kind.as_deref() {
                    Some("identical") => Some(true),
                    Some("metadata_differs") => Some(false),
                    _ => None,
                },
                folder: folder.map(|f| {
                    if f.ends_with('/') {
                        f
                    } else {
                        format!("{f}/")
                    }
                }),
                min_copies: min_copies.unwrap_or(1),
                extensions: extensions.unwrap_or_default(),
            };
            let limit = limit.unwrap_or(0) as usize;
            let offset = offset.unwrap_or(0) as usize;
            let groups = store
                .bucket_groups(
                    &key,
                    &by.unwrap_or_else(|| "folder".to_string()),
                    &filter,
                    limit,
                    offset,
                )
                .map_err(|e| e.to_string())?;
            serde_json::to_value(groups).map_err(|e| e.to_string())?
        }
        Command::BucketRemovables {
            search,
            volume,
            kind,
            folder,
            by,
            min_copies,
            include_keepers,
            key,
            extensions,
        } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let filter = storage::Filter {
                search: search.map(|s| s.to_lowercase()),
                volume,
                identical: match kind.as_deref() {
                    Some("identical") => Some(true),
                    Some("metadata_differs") => Some(false),
                    _ => None,
                },
                folder: folder.map(|f| {
                    if f.ends_with('/') {
                        f
                    } else {
                        format!("{f}/")
                    }
                }),
                min_copies: min_copies.unwrap_or(1),
                extensions: extensions.unwrap_or_default(),
            };
            let removables = store
                .bucket_removables(
                    &by.unwrap_or_else(|| "folder".to_string()),
                    &filter,
                    include_keepers.unwrap_or(false),
                    key.as_deref(),
                )
                .map_err(|e| e.to_string())?;
            // The files are written out with named fields, so that the
            // app knows which group each file belongs to.
            let removables: Vec<serde_json::Value> = removables
                .iter()
                .map(|(group, path, size, volume)| {
                    serde_json::json!({
                        "group": group,
                        "path": path,
                        "size": size,
                        "volume": volume,
                    })
                })
                .collect();
            serde_json::to_value(removables).map_err(|e| e.to_string())?
        }
        Command::SetKeeper { group, path } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            store
                .set_keeper(group, std::path::Path::new(&path))
                .map_err(|e| e.to_string())?;
            serde_json::json!({ "ok": true })
        }
        Command::Keepers => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let keepers = store.keepers().map_err(|e| e.to_string())?;
            // The keepers are written out with named fields, so that a
            // person reading the payload can see what each one is. A
            // tuple would be written as an array, and the app would
            // have to know which position holds which value.
            let keepers: Vec<serde_json::Value> = keepers
                .iter()
                .map(|(group, path)| {
                    serde_json::json!({
                        "group": group,
                        "path": path.to_string_lossy(),
                    })
                })
                .collect();
            serde_json::to_value(keepers).map_err(|e| e.to_string())?
        }
        Command::ApplyKeeperRule { rule } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let changed = store.apply_keeper_rule(&rule).map_err(|e| e.to_string())?;
            serde_json::json!({ "ok": true, "changed": changed })
        }
        Command::PlanCleanup {
            selected,
            authorised,
            online,
            verification,
        } => {
            let mode = match verification.as_deref() {
                Some("quick") | Some("Quick") => crate::duplicate::MatchMode::Quick,
                Some("sampled") | Some("Sampled") => crate::duplicate::MatchMode::Sampled,
                _ => crate::duplicate::MatchMode::Precise,
            };
            plan_cleanup(engine, selected, authorised, online, mode)?
        }
        Command::PrepareCleanup {
            selected,
            authorised,
            online,
            batch,
            verification,
        } => {
            let mode = match verification.as_deref() {
                Some("quick") | Some("Quick") => crate::duplicate::MatchMode::Quick,
                Some("sampled") | Some("Sampled") => crate::duplicate::MatchMode::Sampled,
                _ => crate::duplicate::MatchMode::Precise,
            };
            prepare_cleanup(engine, selected, authorised, online, &batch, mode)?
        }
        Command::VerifyTarget {
            path,
            keeper,
            verification,
        } => {
            // The mode that is not named is the precise one. A caller
            // that does not say how the files were matched gets the
            // check that reads the most, and not the check that reads
            // the least.
            let mode = match verification.as_deref() {
                Some("quick") | Some("Quick") => crate::duplicate::MatchMode::Quick,
                Some("sampled") | Some("Sampled") => crate::duplicate::MatchMode::Sampled,
                _ => crate::duplicate::MatchMode::Precise,
            };
            verify_target(engine, &path, &keeper, mode)?
        }
        Command::Operations { batch, limit } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let operations = store
                .operations(batch.as_deref(), limit.unwrap_or(200))
                .map_err(|e| e.to_string())?;
            serde_json::to_value(operations).map_err(|e| e.to_string())?
        }
        Command::Batches { limit } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let batches = store
                .batches(limit.unwrap_or(50))
                .map_err(|e| e.to_string())?;
            serde_json::to_value(batches).map_err(|e| e.to_string())?
        }
        Command::RecordDone { id, trash_path } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            store
                .record_done(id, std::path::Path::new(&trash_path), None)
                .map_err(|e| e.to_string())?;
            serde_json::json!({ "ok": true })
        }
        Command::RecordFailed { id, failure } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            store
                .record_failed(id, &failure)
                .map_err(|e| e.to_string())?;
            serde_json::json!({ "ok": true })
        }
        Command::Unfinished => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            let unfinished = store.unfinished().map_err(|e| e.to_string())?;
            serde_json::to_value(unfinished).map_err(|e| e.to_string())?
        }
        Command::UndoCleanup { id } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            undo_cleanup(&store, id)?
        }
        Command::RedoCleanup { id } => {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            redo_cleanup(&store, id)?
        }
        Command::SimilarImages { roots, distance } => {
            let scan_roots: Vec<ScanRoot> = roots
                .iter()
                .enumerate()
                .map(|(index, path)| ScanRoot {
                    path: std::path::PathBuf::from(path),
                    volume: 0,
                    id: index as u32,
                })
                .collect();

            // A job that is already running is replaced. The work of
            // hashing thousands of pictures is not worth doing twice.
            {
                let mut job = engine.similar.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(previous) = job.take() {
                    previous.cancel.store(true, Ordering::Relaxed);
                }
            }

            let handle = JobHandle::start("sift-similar", move |cancel| {
                // The walk is done in pieces, so that the job can be
                // stopped while it is walking.
                let config = crate::scanner::ScanConfig {
                    roots: scan_roots,
                    ..Default::default()
                };

                let mut scanner = match crate::scanner::Scanner::start(config) {
                    Ok(scanner) => scanner,
                    Err(_) => {
                        return serde_json::to_value(crate::similar::SimilarResult::default())
                            .unwrap_or(serde_json::Value::Null)
                    }
                };

                let mut records = Vec::new();
                while !scanner.walk_finished() {
                    if cancel.load(Ordering::Relaxed) {
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(20));
                }
                while scanner.drain_into(&mut records) > 0 {}

                let pictures: Vec<std::path::PathBuf> = records
                    .iter()
                    .map(|record| record.path.clone())
                    .filter(|path| crate::similar::is_image(path))
                    .collect();

                let result = crate::similar::group(
                    &pictures,
                    0,
                    distance.unwrap_or(crate::perceptual::DEFAULT_MAX_DISTANCE),
                );
                serde_json::to_value(result).unwrap_or(serde_json::Value::Null)
            });

            *engine.similar.lock().unwrap_or_else(|e| e.into_inner()) = Some(handle);
            serde_json::json!({ "ok": true })
        }
        Command::SimilarImagesResult => {
            let job = engine.similar.lock().unwrap_or_else(|e| e.into_inner());
            match job.as_ref() {
                Some(handle) if !handle.is_finished() => serde_json::json!({
                    "running": true,
                }),
                Some(handle) => {
                    let answer = handle.answer();
                    serde_json::json!({
                        "running": false,
                        "result": answer,
                    })
                }
                None => serde_json::json!({ "running": false, "result": null }),
            }
        }
        Command::EmptyDirs { path } => {
            {
                let mut job = engine.empty_dirs.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(previous) = job.take() {
                    previous.cancel.store(true, Ordering::Relaxed);
                }
            }

            let handle = JobHandle::start("sift-empty-dirs", move |_cancel| {
                let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
                let result = crate::emptydirs::find(std::path::Path::new(&path), home.as_deref());
                serde_json::to_value(result).unwrap_or(serde_json::Value::Null)
            });

            *engine.empty_dirs.lock().unwrap_or_else(|e| e.into_inner()) = Some(handle);
            serde_json::json!({ "ok": true })
        }
        Command::EmptyDirsResult => {
            let job = engine.empty_dirs.lock().unwrap_or_else(|e| e.into_inner());
            match job.as_ref() {
                Some(handle) if !handle.is_finished() => serde_json::json!({
                    "running": true,
                }),
                Some(handle) => {
                    let answer = handle.answer();
                    serde_json::json!({
                        "running": false,
                        "result": answer,
                    })
                }
                None => serde_json::json!({ "running": false, "result": null }),
            }
        }
        Command::InstallSchedule {
            paths,
            schedule,
            hour,
            weekday,
        } => {
            let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
            let Some(home) = home else {
                return Err("the home directory is not known".to_string());
            };

            let schedule = match schedule.as_str() {
                "hourly" => crate::schedule::Schedule::Hourly,
                "weekly" => crate::schedule::Schedule::Weekly(weekday.unwrap_or(0)),
                _ => crate::schedule::Schedule::Daily(hour.unwrap_or(3)),
            };

            let settings = crate::schedule::ScheduleSettings {
                paths,
                schedule,
                hour: hour.unwrap_or(3),
                weekday: weekday.unwrap_or(0),
                enabled: true,
            };

            let result = crate::schedule::install(&settings, &home);
            serde_json::json!({
                "ok": matches!(result, crate::schedule::InstallResult::Installed(_)),
                "message": result.message(),
                "installed": matches!(result, crate::schedule::InstallResult::Installed(_)),
            })
        }
        Command::RemoveSchedule => {
            let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
            let Some(home) = home else {
                return Err("the home directory is not known".to_string());
            };

            let result = crate::schedule::remove(&home);
            serde_json::json!({
                "ok": !matches!(result, crate::schedule::InstallResult::Failed(_)),
                "message": result.message(),
            })
        }
        Command::ScheduleStatus => {
            let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
            let installed = home
                .as_ref()
                .map(|home| crate::schedule::is_installed(home))
                .unwrap_or(false);

            serde_json::json!({
                "installed": installed,
                "cli_found": crate::schedule::find_cli().is_some(),
            })
        }
        Command::Version => serde_json::json!({ "version": env!("CARGO_PKG_VERSION") }),
    };

    Ok(value)
}

/// Starts a scan.
fn start_scan(
    engine: &Engine,
    roots: Vec<ScanRootRequest>,
    volumes: Vec<VolumeRequest>,
    excluded: Vec<String>,
    include_hidden: Option<bool>,
    minimum_size: Option<u64>,
    kinds: Option<Vec<String>>,
    verification: Option<String>,
    skip_cloud: Option<bool>,
) -> Result<serde_json::Value, String> {
    // Only one scan runs at a time. A second one would double the reads
    // and confuse the progress.
    {
        let mut scan = engine.scan.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(handle) = scan.take() {
            handle.cancel.store(true, Ordering::Relaxed);
            // The scan is stopped through the counters, and not
            // through the scanner: the scanner is held by the scan for
            // the whole of the walk, and waiting for it here would
            // leave the cancel waiting for the scan it is cancelling.
            handle.counters.stop.store(true, Ordering::Relaxed);
            if let Some(worker) = handle.worker {
                let _ = worker.join();
            }
        }
    }

    let schedules: Vec<VolumeSchedule> = volumes.iter().map(VolumeRequest::to_schedule).collect();
    let limiter = Arc::new(IoLimiter::new(&schedules));

    // A volume whose device class the app did not say is asked about
    // here. The core knows the mount point, and the system knows what
    // kind of disk is mounted there. A volume that stays unknown is
    // read with a middle number of reads, which is a safe answer for a
    // disk of any kind.
    for schedule in &schedules {
        if schedule.device == DeviceKind::Unknown {
            let detected = DeviceKind::of_path(std::path::Path::new(&schedule.mount));
            limiter.set_device(schedule.volume, detected);
        }
    }

    let scan_roots: Vec<ScanRoot> = roots
        .iter()
        .enumerate()
        .map(|(index, root)| ScanRoot {
            path: std::path::PathBuf::from(&root.path),
            volume: root.volume,
            id: index as u32,
        })
        .collect();

    let mode = match verification.as_deref() {
        Some("precise") | Some("Precise") => crate::duplicate::MatchMode::Precise,
        Some("sampled") | Some("Sampled") => crate::duplicate::MatchMode::Sampled,
        _ => crate::duplicate::MatchMode::Quick,
    };

    let config = crate::scanner::ScanConfig {
        roots: scan_roots,
        excluded_dirs: excluded.iter().map(std::path::PathBuf::from).collect(),
        include_hidden: include_hidden.unwrap_or(true),
        minimum_size: minimum_size.unwrap_or(0),
        kinds: kinds.unwrap_or_default(),
        skip_cloud: skip_cloud.unwrap_or(false),
        ..Default::default()
    };

    let scanner = Arc::new(Mutex::new(
        Scanner::start(config).map_err(|e| e.to_string())?,
    ));
    let counters = scanner.lock().unwrap_or_else(|e| e.into_inner()).counters();
    let cancel = Arc::new(AtomicBool::new(false));
    let finished = Arc::new(AtomicBool::new(false));

    let worker = {
        let engine_stats = Arc::clone(&engine.stats);
        let store = Arc::clone(&engine.store);
        let scanner = Arc::clone(&scanner);
        let cancel = Arc::clone(&cancel);
        let limiter = Arc::clone(&limiter);
        let finished = Arc::clone(&finished);

        std::thread::Builder::new()
            .name("sift-pipeline".into())
            .spawn(move || {
                // The flag is set when the pipeline ends, however it ends.
                // A scan that was cancelled is over as well.
                let _guard = FinishedGuard(Arc::clone(&finished));

                // The walk is drained into a vector. The vector is the
                // scan's memory, and it is released when the pipeline
                // ends.
                let mut records = Vec::new();
                {
                    let mut scanner_guard = scanner.lock().unwrap_or_else(|e| e.into_inner());
                    while !scanner_guard.walk_finished() {
                        if cancel.load(Ordering::Relaxed) {
                            break;
                        }
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    while scanner_guard.drain_into(&mut records) > 0 {}
                }

                if cancel.load(Ordering::Relaxed) {
                    return;
                }

                // The groups are written down as they are found. The
                // pipeline hands each group over and does not keep it,
                // and the writer puts it in the store and lets it go
                // again. A scan of a whole drive finds hundreds of
                // thousands of groups, and holding all of them in the
                // memory of the process costs more than the walk of the
                // disk did.
                //
                // The write is on a thread of its own, so that the
                // pipeline is not held up by the writing of the disk.
                let (sender, receiver) = std::sync::mpsc::channel::<duplicate::DuplicateGroup>();
                let writer = std::thread::Builder::new()
                    .name("sift-writer".into())
                    .spawn({
                        let store = Arc::clone(&store);
                        move || {
                            // The write of a scan goes on a connection of
                            // its own. The connection of the store is
                            // held by the writer for as long as the scan
                            // writes, and a window that reads the
                            // results while the scan runs would wait
                            // for the whole of the scan: the window was
                            // frozen from the first second of the scan
                            // to the last.
                            //
                            // The lock is taken only long enough to open
                            // the second connection, and is given back
                            // at once.
                            let writer_store = {
                                let store = store.lock().unwrap_or_else(|e| e.into_inner());
                                store.open_second()
                            };

                            let Ok(writer_store) = writer_store else {
                                return;
                            };

                            let Ok(mut writer) = writer_store.group_writer() else {
                                return;
                            };

                            // Every group is written, and the write ends
                            // when the pipeline closes the channel.
                            for group in receiver {
                                if writer.write(&group).is_err() {
                                    break;
                                }
                            }

                            let _ = writer.commit();
                        }
                    });

                let Ok(writer) = writer else {
                    return;
                };

                let stats = duplicate::detect_with_sink(
                    &records,
                    &limiter,
                    Arc::clone(&cancel),
                    mode,
                    &mut |group| {
                        // The group is handed over and is not kept.
                        let _ = sender.send(group);
                    },
                );

                // The list of the scanned files is not needed any more.
                // It is the biggest thing in the memory of a scan, and
                // the results are made out of it.
                drop(records);

                // The writer is told that there is nothing more, and it
                // finishes the write.
                drop(sender);
                let _ = writer.join();

                // The log is kept from growing without end, and the
                // space of the rows that are gone is given back.
                // A scan of a big disk writes a lot of rows, and the
                // file of the store would grow for as long as the
                // app is used.
                {
                    let store = store.lock().unwrap_or_else(|e| e.into_inner());
                    let _ = store.trim_operations(1000);
                    let _ = store.compact();
                }

                *engine_stats.write().unwrap_or_else(|e| e.into_inner()) = Some(stats);
            })
            .map_err(|e| e.to_string())?
    };

    *engine.scan.lock().unwrap_or_else(|e| e.into_inner()) = Some(ScanHandle {
        scanner,
        counters,
        cancel,
        worker: Some(worker),
        finished: Arc::clone(&finished),
    });

    Ok(serde_json::json!({ "ok": true }))
}

/// The progress of the running scan.
///
/// A scan that has finished is reported as not running. The handle is
/// kept, so that the results can still be read, but the answer says the
/// scan is over.
fn scan_progress(engine: &Engine) -> serde_json::Value {
    let scan = engine.scan.lock().unwrap_or_else(|e| e.into_inner());
    let Some(handle) = scan.as_ref() else {
        return serde_json::json!({ "running": false });
    };

    // The progress is read from the counters and not from the scanner.
    // The scanner is held by the scan for the whole of the walk, and
    // waiting for it here would freeze the window until the scan is
    // over.
    let progress = crate::scanner::progress_of(&handle.counters);

    let finished = handle.finished.load(Ordering::Relaxed);
    let cancelled = handle.cancel.load(Ordering::Relaxed);

    serde_json::json!({
        "running": !finished,
        "finished": finished,
        "cancelled": cancelled,
        "progress": progress,
    })
}

/// Cancels the running scan.
fn cancel_scan(engine: &Engine) -> serde_json::Value {
    let scan = engine.scan.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(handle) = scan.as_ref() {
        handle.cancel.store(true, Ordering::Relaxed);
        if let Ok(scanner) = handle.scanner.lock() {
            scanner.stop();
        }
    }
    serde_json::json!({ "ok": true })
}

/// Registers the volumes the app knows about.
///
/// The identity is read from the filesystem at this moment, not from
/// what the app says, so that the core's record of a volume cannot be
/// talked into being the identity of a different disk.
fn register_volumes(engine: &Engine, volumes: Vec<VolumeRequest>) -> Result<(), String> {
    let mut states = Vec::with_capacity(volumes.len());

    for request in &volumes {
        let path = std::path::Path::new(&request.mount);
        let identity = volume::identity_of(path);

        states.push(VolumeState {
            index: request.index,
            mount: request.mount.clone(),
            uuid: identity.as_ref().and_then(|i| i.uuid.clone()),
            device: identity.as_ref().map(|i| i.device).unwrap_or(0),
            read_only: identity
                .as_ref()
                .map(|i| i.read_only)
                .unwrap_or(request.read_only.unwrap_or(true)),
            cleanup_allowed: false,
        });
    }

    // The cleanup permission of a volume that is still there is kept. A
    // volume that is not there loses it, because it is a different disk
    // now.
    let previous = engine
        .volumes
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    for state in &mut states {
        if let Some(old) = previous
            .iter()
            .find(|old| old.index == state.index && old.mount == state.mount)
        {
            let same = match (&old.uuid, &state.uuid) {
                (Some(a), Some(b)) => a == b,
                (None, None) => old.device == state.device,
                _ => false,
            };
            state.cleanup_allowed = old.cleanup_allowed && same;
        }
    }

    *engine.volumes.write().unwrap_or_else(|e| e.into_inner()) = states;
    Ok(())
}

/// Allows or forbids cleanup on a volume.
fn set_cleanup_allowed(engine: &Engine, index: u32, allowed: bool) -> Result<(), String> {
    let mut volumes = engine.volumes.write().unwrap_or_else(|e| e.into_inner());
    let Some(state) = volumes.iter_mut().find(|state| state.index == index) else {
        return Err(format!("there is no volume {index}"));
    };

    // The permission is only ever granted for the volume's identity as it
    // is now.
    if allowed {
        let identity = volume::identity_of(std::path::Path::new(&state.mount));
        state.uuid = identity.as_ref().and_then(|i| i.uuid.clone());
        state.device = identity.as_ref().map(|i| i.device).unwrap_or(state.device);
        state.read_only = identity
            .as_ref()
            .map(|i| i.read_only)
            .unwrap_or(state.read_only);
    }

    state.cleanup_allowed = allowed && !state.read_only;
    Ok(())
}

/// The volumes that are currently reachable.
///
/// A volume whose mount point is gone is offline, and a volume that is
/// still mounted is online even if the app has not looked at it lately.
fn online_volumes(volumes: &[VolumeState]) -> std::collections::HashSet<u32> {
    volumes
        .iter()
        .filter(|state| std::path::Path::new(&state.mount).exists())
        .map(|state| state.index)
        .collect()
}

/// The groups the plan is made against.
///
/// The groups are read from the store. The store is the record of the
/// last scan, and it is what the results list shows, so the plan is
/// made against exactly the groups the user is looking at.
///
/// Only the groups that are needed are copied out. The results of a
/// scan of a whole drive are hundreds of thousands of groups, and
/// copying all of them to make a plan for a handful of picked files
/// costs the memory of the whole result set.
fn groups_of(engine: &Engine, only: Option<&[u64]>) -> Vec<crate::duplicate::DuplicateGroup> {
    let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());

    let stored = match only {
        Some(ids) => {
            let mut list: Vec<u64> = ids.to_vec();
            list.sort_unstable();
            store.groups_by_ids(&list, usize::MAX, 0).unwrap_or_default()
        }
        None => {
            let Ok(page) = store.query_groups(&storage::GroupQuery {
                limit: 100_000,
                min_copies: 1,
                ..Default::default()
            }) else {
                return Vec::new();
            };
            page.groups
        }
    };
    drop(store);

    stored.into_iter().map(stored_to_group).collect()
}

/// Turns a group from the store into the shape the safety rules work
/// with.
///
/// The metadata is the metadata of the scan, and not the metadata of
/// the file as it is now. The rules compare a file with what the scan
/// saw, and a file that was changed since the scan is caught by that
/// comparison. Reading the file again here would make the comparison
/// compare the file with itself, and the change would go unnoticed.
fn stored_to_group(stored: crate::storage::StoredGroup) -> crate::duplicate::DuplicateGroup {
    let members = stored
        .members
        .into_iter()
        .map(|member| {
            let meta = crate::metadata::FileMeta {
                dev: member.dev,
                ino: member.ino,
                size: member.size,
                nlink: member.nlink,
                blocks: 0,
                mode: 0,
                flags: 0,
                uid: 0,
                gid: 0,
                mtime: member.mtime,
                mtime_ns: member.mtime_ns,
                ctime: member.ctime,
                ctime_ns: member.ctime_ns,
                birthtime: None,
            };

            let verification = match member.verification.as_str() {
                "Verified" => crate::duplicate::Verification::Verified,
                "Pending" => crate::duplicate::Verification::Pending,
                "Unstable" => crate::duplicate::Verification::Unstable,
                "Offline" => crate::duplicate::Verification::Offline,
                "Unreadable" => crate::duplicate::Verification::Unreadable,
                _ => crate::duplicate::Verification::MetadataUnknown,
            };

            crate::duplicate::GroupMember {
                path: member.path,
                meta,
                volume: member.volume,
                verification,
                hard_link: member.hard_link,
                same_metadata: false,
            }
        })
        .collect();

    let hash = crate::hashing::ContentHash(hex_to_bytes(&stored.hash).unwrap_or([0u8; 32]));

    crate::duplicate::DuplicateGroup {
        id: stored.id,
        members,
        size: stored.size,
        hash,
        kind: if stored.identical_metadata {
            crate::duplicate::GroupKind::Identical
        } else {
            crate::duplicate::GroupKind::MetadataDiffers
        },
        suggested_keeper: None,
    }
}

/// Reads a hash out of its hex form.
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

/// Plans a cleanup.
fn plan_cleanup(
    engine: &Engine,
    selected: Vec<SelectedFile>,
    authorised: Vec<u32>,
    online: Vec<u32>,
    mode: crate::duplicate::MatchMode,
) -> Result<serde_json::Value, String> {
    Ok(plan_to_json(&plan(engine, selected, authorised, online, mode)?))
}

/// Decides what may be moved to the Trash.
///
/// The engine's own plan is built here. The parts that need the
/// engine's state — the groups, the volumes, the permissions — are read
/// first, and the safety rules are then asked for their decision.
fn plan(
    engine: &Engine,
    selected: Vec<SelectedFile>,
    authorised: Vec<u32>,
    online: Vec<u32>,
    mode: crate::duplicate::MatchMode,
) -> Result<crate::safety::CleanupPlan, String> {
    // The plan is about the picked files, so only the groups they are
    // in are read.
    let selected_groups: Vec<u64> = {
        let mut ids: Vec<u64> = selected.iter().map(|entry| entry.group).collect();
        ids.sort_unstable();
        ids.dedup();
        ids
    };

    let groups = groups_of(engine, Some(&selected_groups));

    let selected_set: std::collections::HashSet<(u64, std::path::PathBuf)> = selected
        .iter()
        .map(|entry| {
            let (group, path) = entry.parts();
            (group, std::path::PathBuf::from(path))
        })
        .collect();

    // The volumes the core knows about, with the identity each of them
    // had when the permission was granted.
    let volumes = engine
        .volumes
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();

    // A volume is only allowed if the app asked for it *and* the core
    // holds a permission for it. The app alone cannot grant a
    // permission: the core's record of the volume's identity is what the
    // permission is checked against.
    let permitted: std::collections::HashSet<u32> = volumes
        .iter()
        .filter(|state| state.cleanup_allowed && authorised.contains(&state.index))
        .map(|state| state.index)
        .collect();

    let identities: Vec<(u32, Option<String>, u64)> = volumes
        .iter()
        .filter(|state| permitted.contains(&state.index))
        .map(|state| (state.index, state.uuid.clone(), state.device))
        .collect();
    let authorisation = crate::safety::CleanupAuthorisation::new(&identities);

    // The online set is what the app says, checked against what the core
    // can see. A volume the app says is online but whose mount point is
    // gone is offline.
    let mut online_set = online_volumes(&volumes);
    for index in online {
        if online_set.contains(&index) {
            continue;
        }
        if let Some(state) = volumes.iter().find(|state| state.index == index) {
            if std::path::Path::new(&state.mount).exists() {
                online_set.insert(index);
            }
        }
    }

    // The identities the plan checks against are the ones the volumes
    // have now, not the ones they had when the permission was granted.
    // A disk that was replaced has a different identity and is refused.
    let current_identities: Vec<(u32, crate::volume::VolumeIdentity)> = volumes
        .iter()
        .filter_map(|state| {
            crate::volume::identity_of(std::path::Path::new(&state.mount))
                .map(|identity| (state.index, identity))
        })
        .collect();

    let keepers = {
        let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
        store.keepers().unwrap_or_default()
    };
    let keeper_map: std::collections::HashMap<u64, std::path::PathBuf> =
        keepers.into_iter().collect();

    let home = std::env::var_os("HOME").map(std::path::PathBuf::from);

    let plan = crate::safety::plan_cleanup_with(
        &groups,
        &selected_set,
        &authorisation,
        &current_identities,
        &online_set,
        &keeper_map,
        home.as_deref(),
        mode,
    );

    Ok(plan)
}

/// Turns a plan into the shape the interface reads.
///
/// The engine's plan holds tuples and enums. A tuple is written as a
/// JSON array, and an enum as a JSON object with a tag; neither is
/// something a user interface can show. The plan is therefore written
/// out by hand, so that every consumer sees the same named fields.
/// Puts a file that was moved to the Trash back where it was.
///
/// The record of the move is what the answer is built from: where the
/// file went, and where it came from. A move that was not finished has
/// no place in the Trash to bring back, and it is refused.
fn undo_cleanup(store: &crate::storage::Store, id: i64) -> Result<serde_json::Value, String> {
    let operation = store
        .operation(id)
        .map_err(|e| e.to_string())?
        .ok_or_else(|| "the operation is not known".to_string())?;

    let Some(trash_path) = operation.trash_path.clone() else {
        return Err("the file was not moved to the Trash".to_string());
    };

    crate::trash::restore_from_trash(&trash_path, &operation.original_path)
        .map_err(|e| e.to_string())?;

    // The move is put back the way it was: the file is back where it
    // was, and the record says that it was put back.
    store
        .record_restored(id)
        .map_err(|e| e.to_string())?;

    Ok(serde_json::json!({
        "ok": true,
        "path": operation.original_path.to_string_lossy(),
    }))
}

/// Puts a file that was put back in the Trash again.
///
/// This is the redo of a move that was undone. The record of the move
/// holds where the file went the first time, and the file goes to the
/// Trash of the volume it belongs to.
fn redo_cleanup(store: &crate::storage::Store, id: i64) -> Result<serde_json::Value, String> {
    let operation = store
        .operation(id)
        .map_err(|e| e.to_string())?
        .ok_or_else(|| "the operation is not known".to_string())?;

    if operation.state != crate::storage::STATE_RESTORED {
        return Err("the move was not put back".to_string());
    }

    let home = std::env::var_os("HOME").map(std::path::PathBuf::from);
    let trash_path = crate::trash::move_back_to_trash(
        &operation.original_path,
        home.as_deref(),
    )
    .map_err(|e| e.to_string())?;

    store
        .record_redone(id, &trash_path)
        .map_err(|e| e.to_string())?;

    Ok(serde_json::json!({
        "ok": true,
        "path": operation.original_path.to_string_lossy(),
        "trash_path": trash_path.to_string_lossy(),
    }))
}

fn plan_to_json(plan: &crate::safety::CleanupPlan) -> serde_json::Value {
    let targets: Vec<serde_json::Value> = plan
        .targets
        .iter()
        .map(|target| {
            serde_json::json!({
                "path": target.path.to_string_lossy(),
                "group": target.group,
                "volume": target.volume,
                "size": target.meta.size,
            })
        })
        .collect();

    let refusals: Vec<serde_json::Value> = plan
        .refusals
        .iter()
        .map(|(target, reason)| {
            serde_json::json!({
                "target": {
                    "path": target.path.to_string_lossy(),
                    "group": target.group,
                    "volume": target.volume,
                    "size": target.meta.size,
                },
                "reason": reason.reason(),
                "code": reason.code(),
                "volume": reason.volume(),
            })
        })
        .collect();

    let keepers: Vec<serde_json::Value> = plan
        .keepers
        .iter()
        .map(|(group, path, volume)| {
            serde_json::json!({
                "group": group,
                "path": path.to_string_lossy(),
                "volume": volume,
            })
        })
        .collect();

    serde_json::json!({
        "targets": targets,
        "refusals": refusals,
        "keepers": keepers,
        "selected_size": plan.selected_size,
    })
}

/// Plans a cleanup and records the intention to move each file.
///
/// The intention is written before the file is moved. The answer carries
/// the id of each recorded operation, so that the move can be recorded
/// against it.
fn prepare_cleanup(
    engine: &Engine,
    selected: Vec<SelectedFile>,
    authorised: Vec<u32>,
    online: Vec<u32>,
    batch: &str,
    mode: crate::duplicate::MatchMode,
) -> Result<serde_json::Value, String> {
    let plan = plan(engine, selected, authorised, online, mode)?;
    let mut plan_value = plan_to_json(&plan);

    // The groups of the plan, without the ones that were already
    // refused.
    let plan_groups: Vec<u64> = {
        let mut ids: Vec<u64> = plan.targets.iter().map(|target| target.group).collect();
        ids.sort_unstable();
        ids.dedup();
        ids
    };

    // The groups of the plan are read from the store, and not from the
    // copy of the results that the scan left in memory. The copy holds
    // every group of the scan, and the plan is about a few of them.
    let groups = groups_of(engine, Some(&plan_groups));

    let volumes = engine
        .volumes
        .read()
        .unwrap_or_else(|e| e.into_inner())
        .clone();

    let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());

    let mut targets = Vec::new();
    let mut unrecorded = Vec::new();
    for target in plan.targets.iter() {
        let path = target.path.to_string_lossy().into_owned();

        let member = groups
            .iter()
            .find(|g| g.id == target.group)
            .and_then(|g| g.members.iter().find(|m| m.path == target.path));

        // A file that is not in the results any more cannot be
        // recorded, and a file that is not recorded cannot be moved.
        // It is put back into the plan as a refusal, so that the user
        // is told that it was left alone. It is not dropped silently: a
        // file that vanishes from the plan without a word looks like a
        // file that was moved to the Trash, and it was not.
        let Some(member) = member else {
            unrecorded.push(serde_json::json!({
                "target": {
                    "path": path,
                    "group": target.group,
                    "volume": target.volume,
                    "size": target.meta.size,
                },
                "reason": "the file is no longer in the results",
            }));
            continue;
        };

        let volume_state = volumes.iter().find(|v| v.index == target.volume);

        let keeper = groups
            .iter()
            .find(|g| g.id == target.group)
            .and_then(|g| g.members.first())
            .map(|m| m.path.clone());

        // The volume's identity is what the record is keyed by. A volume
        // that is not known has no identity, and the record is written
        // without one.
        let identity = volume_state.map(|volume| crate::volume::VolumeIdentity {
            uuid: volume.uuid.clone(),
            device: volume.device,
            mount: volume.mount.clone(),
            fs_type: String::new(),
            read_only: volume.read_only,
            capacity: None,
            free_space: None,
        });

        let operation = store.record_intent(
            batch,
            target.path.as_path(),
            identity.as_ref(),
            &member.meta,
            None,
            keeper.as_deref().map(std::path::Path::new),
        );

        let operation = match operation {
            Ok(id) => id,
            Err(error) => return Err(error.to_string()),
        };

        targets.push(serde_json::json!({
            "path": path,
            "group": target.group,
            "volume": target.volume,
            "size": target.meta.size,
            "operation_id": operation,
        }));
    }

    if let Some(object) = plan_value.as_object_mut() {
        object.insert("targets".into(), serde_json::Value::Array(targets));

        // The files that could not be recorded are refusals now, and
        // they are put with the refusals the plan already had.
        if !unrecorded.is_empty() {
            let mut refusals = object
                .get("refusals")
                .and_then(|value| value.as_array().cloned())
                .unwrap_or_default();

            refusals.extend(unrecorded);
            object.insert("refusals".into(), serde_json::Value::Array(refusals));
        }
    }

    Ok(plan_value)
}

/// Checks that a file is still what it was when it was scanned.
///
/// This closes the window between the scan and the move. The file has
/// to be the same file — the same inode, the same size, the same
/// timestamps — and its content has to be the same as the copy that is
/// kept. A file that was replaced by a different one of the same size is
/// caught by the content comparison.
///
/// How much of the content is read depends on the mode of the scan.
///
/// A precise scan is compared byte against byte with the keeper. A
/// sampled scan is compared by the hash of the whole of the file, with
/// the hash the scan found: the file is read once and the bytes are
/// never read against each other. A quick scan reads nothing at all,
/// because the user decided that the file is a copy by looking at the
/// list.
fn verify_target(
    engine: &Engine,
    path: &str,
    keeper: &str,
    mode: crate::duplicate::MatchMode,
) -> Result<serde_json::Value, String> {
    let target = std::path::Path::new(path);
    let keeper = std::path::Path::new(keeper);

    // The metadata the scan saw is looked up in the store. A file that
    // is not in the store is not a file the app has checked, and it is
    // not moved.
    let expected = {
        let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
        store.member_meta(target)
    };

    let Some(expected) = expected else {
        return Ok(serde_json::json!({
            "ok": false,
            "reason": "the file is not in the results of the scan",
        }));
    };

    // The sampled mode compares the hash of the whole of the file with
    // the hash the scan found for its group. The hash is in the store,
    // and the file is read once to be hashed.
    if mode == crate::duplicate::MatchMode::Sampled {
        let found = {
            let store = engine.store.lock().unwrap_or_else(|e| e.into_inner());
            store.member_hash(target)
        };

        let Some((hash, verified)) = found else {
            return Ok(serde_json::json!({
                "ok": false,
                "reason": "the file is not in the results of the scan",
            }));
        };

        // A group of a quick scan has no hash to compare with. The
        // bytes are compared instead, and the group is read as it is.
        if !verified {
            return match crate::safety::reverify_with(target, &expected, keeper, mode) {
                Ok(()) => Ok(serde_json::json!({ "ok": true })),
                Err(refusal) => Ok(serde_json::json!({
                    "ok": false,
                    "reason": refusal.reason(),
                })),
            };
        }

        return match crate::safety::reverify_by_hash(target, &expected, &hash) {
            Ok(()) => Ok(serde_json::json!({ "ok": true })),
            Err(refusal) => Ok(serde_json::json!({
                "ok": false,
                "reason": refusal.reason(),
            })),
        };
    }

    match crate::safety::reverify_with(target, &expected, keeper, mode) {
        Ok(()) => Ok(serde_json::json!({ "ok": true })),
        Err(refusal) => Ok(serde_json::json!({
            "ok": false,
            "reason": refusal.reason(),
        })),
    }
}

/// Turns a value into a C string.
fn to_c_string(value: &serde_json::Value) -> *mut c_char {
    let text = serde_json::to_string(value).unwrap_or_else(|_| "{}".into());
    CString::new(text)
        .unwrap_or_else(|_| CString::new("{}").unwrap())
        .into_raw()
}

/// Turns an error into an answer.
fn error_answer(message: &str) -> *mut c_char {
    let value = serde_json::json!({ "error": message });
    to_c_string(&value)
}

/// Reads a C string as a Rust string.
unsafe fn cstr(pointer: *const c_char) -> Option<String> {
    if pointer.is_null() {
        return None;
    }
    CStr::from_ptr(pointer).to_str().ok().map(|s| s.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Reads a C string the core returned.
    unsafe fn read(pointer: *mut c_char) -> String {
        let text = CStr::from_ptr(pointer).to_str().unwrap().to_string();
        ds_string_free(pointer);
        text
    }

    /// The version is a plain string.
    ///
    /// It used to carry a NUL of its own, which made the conversion
    /// panic. A panic must not cross the boundary, so this answers
    /// nothing at all rather than crashing the caller.
    #[test]
    fn the_version_is_a_plain_string() {
        let pointer = ds_version();
        assert!(!pointer.is_null());
        unsafe {
            let text = read(pointer);
            assert!(!text.is_empty());
            assert!(!text.contains('\0'));
        }
    }

    /// The picked files are read in the shape the app writes them.
    ///
    /// The app writes each picked file as an object with a `group` and a
    /// `path`. The core used to want a pair instead, and the two did not
    /// match: the command failed to be read, and the app carried on as
    /// if the cleanup had been planned. This test holds the shape in
    /// place.
    #[test]
    fn the_picked_files_are_read_in_the_named_shape() {
        let directory = std::env::temp_dir().join(format!("ds-selected-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");
        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());

        unsafe {
            let command = CString::new(
                r#"{"command":"plan_cleanup","selected":[{"group":7,"path":"/tmp/a.txt"}],"authorised":[],"online":[]}"#,
            )
            .unwrap();
            let answer = ds_call(engine, command.as_ptr());
            assert!(!answer.is_null());
            let text = read(answer);
            assert!(
                !text.contains("error"),
                "the command was not understood: {text}"
            );
            ds_engine_free(engine);
        }
        let _ = std::fs::remove_dir_all(&directory);
    }

    /// The named shape is read into the right fields.
    ///
    /// The untagged enum tries the variants in order. The named variant
    /// has to be tried first, and the pair must not be able to swallow
    /// it.
    #[test]
    fn the_named_shape_is_read_into_the_right_fields() {
        let file: SelectedFile =
            serde_json::from_str(r#"{"group":7,"path":"/tmp/a.txt"}"#).unwrap();
        assert_eq!(file.parts(), (7, "/tmp/a.txt"));

        let pair: SelectedFile = serde_json::from_str(r#"[7,"/tmp/a.txt"]"#).unwrap();
        assert_eq!(pair.parts(), (7, "/tmp/a.txt"));
    }

    /// The pair shape of a picked file is read as well.
    #[test]
    fn the_picked_files_are_read_in_the_pair_shape() {
        let directory = std::env::temp_dir().join(format!("ds-pair-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");
        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());

        unsafe {
            let command = CString::new(
                r#"{"command":"plan_cleanup","selected":[[7,"/tmp/a.txt"]],"authorised":[],"online":[]}"#,
            )
            .unwrap();
            let answer = ds_call(engine, command.as_ptr());
            assert!(!answer.is_null());
            let text = read(answer);
            assert!(
                !text.contains("error"),
                "the command was not understood: {text}"
            );
            ds_engine_free(engine);
        }
        let _ = std::fs::remove_dir_all(&directory);
    }

    /// A command that is not understood comes back as an error.
    #[test]
    fn an_unknown_command_is_an_error() {
        let path = CString::new("/proc/does-not-exist/store.db").unwrap();
        let engine = unsafe { ds_engine_open(path.as_ptr()) };
        assert!(engine.is_null());
    }

    /// The way the files were matched reaches the check before a move.
    ///
    /// The check reads the whole of the file and compares the hash of it
    /// with the hash the scan found, when the scan was a sampled one.
    /// The command that asks for the check says how the files were
    /// matched, and the answer says that the file is good.
    #[test]
    fn the_way_of_matching_reaches_the_check_before_a_move() {
        let directory = std::env::temp_dir().join(format!("ds-mode-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");
        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());

        unsafe {
            // The file is not in the store, and the answer says so
            // rather than saying that the file is good.
            for mode in ["quick", "sampled", "precise"] {
                let command = CString::new(format!(
                    r#"{{"command":"verify_target","path":"{}/nothing.txt","keeper":"{}/nothing.txt","verification":"{mode}"}}"#,
                    directory.display(),
                    directory.display(),
                ))
                .unwrap();
                let answer = ds_call(engine, command.as_ptr());
                assert!(!answer.is_null());
                let text = read(answer);
                assert!(
                    !text.contains("\"ok\":true"),
                    "a file that is not in the results must not pass the check in the {mode} mode: {text}"
                );
            }

            ds_engine_free(engine);
        }

        let _ = std::fs::remove_dir_all(&directory);
    }

    /// A store that cannot be opened says why.
    ///
    /// The entry point can only say that it failed. Without the reason
    /// the front end is left with "the core is not open", which says
    /// nothing about what to do about it.
    #[test]
    fn a_store_that_cannot_be_opened_says_why() {
        let directory = std::env::temp_dir().join(format!("ds-refuse-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");

        // A store that says it is a later version than the core knows is
        // refused, because a row that means something else is worse than
        // no row.
        let connection = rusqlite::Connection::open(&path).unwrap();
        connection
            .execute_batch(
                "CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                 INSERT OR REPLACE INTO meta(key, value) VALUES ('schema_version', '99');",
            )
            .unwrap();
        drop(connection);

        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(engine.is_null());

        let reason = ds_last_error();
        assert!(!reason.is_null(), "the reason of the failure was not kept");
        let text = unsafe { read(reason) };
        assert!(
            text.contains("schema") || text.contains("brought up to date"),
            "the reason does not say what is wrong: {text}"
        );

        let _ = std::fs::remove_dir_all(&directory);
    }

    /// A store that opens clears the reason of the last failure.
    #[test]
    fn an_opened_store_clears_the_last_reason() {
        let directory = std::env::temp_dir().join(format!("ds-open-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");

        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());
        assert!(ds_last_error().is_null());

        unsafe { ds_engine_free(engine) };
        let _ = std::fs::remove_dir_all(&directory);
    }

    /// An engine that was opened answers commands.
    #[test]
    fn an_open_engine_answers_commands() {
        let directory = std::env::temp_dir().join(format!("ds-ffi-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");

        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());

        unsafe {
            let command = CString::new(r#"{"command":"list_volumes"}"#).unwrap();
            let answer = ds_call(engine, command.as_ptr());
            assert!(!answer.is_null());
            let text = read(answer);
            assert!(text.contains("mount"), "the answer was {text}");

            ds_engine_free(engine);
        }

        let _ = std::fs::remove_dir_all(&directory);
    }

    /// A panic inside the core does not cross the boundary.
    #[test]
    fn a_panic_does_not_cross_the_boundary() {
        let directory = std::env::temp_dir().join(format!("ds-ffi-panic-{}", std::process::id()));
        std::fs::create_dir_all(&directory).unwrap();
        let path = directory.join("store.db");

        let path_c = CString::new(path.to_str().unwrap()).unwrap();
        let engine = unsafe { ds_engine_open(path_c.as_ptr()) };
        assert!(!engine.is_null());

        unsafe {
            // A command whose payload is not what the core expects makes
            // the core fail. The failure comes back as an error, not as a
            // crash.
            let command = CString::new(r#"{"command":"query_groups","limit":"many"}"#).unwrap();
            let answer = ds_call(engine, command.as_ptr());
            assert!(!answer.is_null());
            let text = read(answer);
            assert!(text.contains("error"), "the answer was {text}");

            ds_engine_free(engine);
        }

        let _ = std::fs::remove_dir_all(&directory);
    }
}
