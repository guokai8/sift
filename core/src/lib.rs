//! The Sift core.
//!
//! The core finds files that have exactly the same content and lets the
//! app move the unwanted copies to the Trash. It does nothing else: it
//! does not guess which copy to keep, and it never deletes anything.
//!
//! The parts:
//!
//! * [`volume`] — which volumes are mounted, and what their identity is.
//! * [`scanner`] — the parallel walk that finds the files.
//! * [`metadata`] — the identity of a file, and the metadata that makes
//!   two files with the same content non-equivalent.
//! * [`hashing`] — the sampled hash, the whole-file hash and the
//!   byte-for-byte comparison.
//! * [`duplicate`] — the pipeline that puts those together.
//! * [`perceptual`] — the hash of what a picture looks like.
//! * [`similar`] — the groups of pictures that look the same.
//! * [`emptydirs`] — the folders that hold nothing.
//! * [`schedule`] — the background agent that runs a scan on a timer.
//! * [`trash`] — where the Trash of a volume is.
//! * [`scheduler`] — how many reads may be in flight on each device.
//! * [`browser`] — the folder panel's directory listings.
//! * [`safety`] — the rules that decide what may be moved to the Trash.
//! * [`storage`] — the results and the operation log.
//! * [`ffi`] — the C ABI the app calls.

pub mod browser;
pub mod duplicate;
pub mod emptydirs;
pub mod ffi;
pub mod hashing;
pub mod metadata;
pub mod perceptual;
pub mod safety;
pub mod scanner;
pub mod schedule;
pub mod scheduler;
pub mod similar;
pub mod storage;
pub mod trash;
pub mod volume;
