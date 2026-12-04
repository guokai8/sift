//! Tests for the two ways of matching files.
//!
//! The quick way puts files together by their name and their size and
//! reads nothing. The precise way compares the bytes. Neither of them
//! may remove a file that is not really a copy of another one.

use sift_core::duplicate::{self, match_name, MatchMode, Verification};
use sift_core::metadata::FileMeta;
use sift_core::scanner::FileRecord;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;

fn temp_dir(tag: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("ds-match-{tag}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn record(path: &Path) -> FileRecord {
    let meta = std::fs::metadata(path).unwrap();
    FileRecord {
        path: path.to_path_buf(),
        meta: FileMeta::read(&meta),
        volume: 0,
        root: 0,
    }
}

fn detect(records: &[FileRecord], mode: MatchMode) -> duplicate::PipelineResult {
    let limiter = sift_core::scheduler::IoLimiter::default();
    let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));
    duplicate::detect_with(records, &limiter, cancel, mode)
}

// ------------------------------------------------------------- the name

#[test]
fn the_marks_of_a_copy_are_taken_off_the_name() {
    for (name, expected) in [
        ("movie.mp4", "movie.mp4"),
        ("movie (1).mp4", "movie.mp4"),
        ("movie (2).mp4", "movie.mp4"),
        ("movie copy.mp4", "movie.mp4"),
        ("movie - copy.mp4", "movie.mp4"),
        ("movie_copy.mp4", "movie.mp4"),
        ("movie-copy.mp4", "movie.mp4"),
        ("movie.backup.mp4", "movie.backup.mp4"),
    ] {
        assert_eq!(
            match_name(Path::new(name)),
            expected.as_bytes(),
            "the name of {name} was not read the way it should be"
        );
    }
}

#[test]
fn the_extension_is_part_of_the_name() {
    // Two files of the same stem and of a different kind are not the
    // same file.
    assert_ne!(
        match_name(Path::new("report.pdf")),
        match_name(Path::new("report.txt"))
    );
}

// ------------------------------------------------------------ the quick way

#[test]
fn the_quick_way_finds_a_renamed_copy_without_reading_anything() {
    let dir = temp_dir("quick");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    let bytes = vec![1u8; 500 * 1024];
    std::fs::write(&a, &bytes).unwrap();
    std::fs::write(&b, &bytes).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Quick);

    assert_eq!(result.groups.len(), 1, "the copy was not found");
    assert_eq!(result.groups[0].members.len(), 2);

    let read = result.stats.partial_bytes
        + result.stats.compare_bytes
        + result.stats.full_bytes;
    assert_eq!(read, 0, "the quick way must not read the files");

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_quick_way_keeps_files_of_a_different_size_apart() {
    let dir = temp_dir("sizes");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    std::fs::write(&a, vec![1u8; 500 * 1024]).unwrap();
    std::fs::write(&b, vec![1u8; 400 * 1024]).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Quick);

    assert!(result.groups.is_empty(), "the sizes differ");

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_quick_way_does_not_claim_that_the_bytes_are_the_same() {
    // The files have the same name and the same size but hold different
    // bytes. The quick way cannot know that, and it must not say that
    // it does.
    let dir = temp_dir("claims");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    std::fs::write(&a, vec![1u8; 500 * 1024]).unwrap();
    std::fs::write(&b, vec![2u8; 500 * 1024]).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Quick);

    assert_eq!(result.groups.len(), 1);
    for member in &result.groups[0].members {
        assert_eq!(
            member.verification,
            Verification::Pending,
            "a file of the quick way is a suspect, not a confirmed copy"
        );
    }

    let _ = std::fs::remove_dir_all(&dir);
}

// ----------------------------------------------------------- the precise way

#[test]
fn the_precise_way_confirms_the_bytes() {
    let dir = temp_dir("precise");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    let bytes = vec![1u8; 500 * 1024];
    std::fs::write(&a, &bytes).unwrap();
    std::fs::write(&b, &bytes).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Precise);

    assert_eq!(result.groups.len(), 1);
    for member in &result.groups[0].members {
        assert_eq!(member.verification, Verification::Verified);
    }

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_precise_way_tells_files_that_differ_apart() {
    let dir = temp_dir("different");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    std::fs::write(&a, vec![1u8; 500 * 1024]).unwrap();
    std::fs::write(&b, vec![2u8; 500 * 1024]).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Precise);

    assert!(
        result.groups.is_empty(),
        "two files of the same name and size but of different bytes are not duplicates"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

// ---------------------------------------------------------- the sampled way

#[test]
fn the_sampled_way_finds_a_copy_that_was_renamed() {
    // The two files hold the same bytes, and their names have nothing
    // to do with each other. The quick way cannot find them, because it
    // looks at the name, and the sampled way can.
    let dir = temp_dir("sampled");
    let a = dir.join("holiday.mp4");
    let b = dir.join("IMG_0042.mov");
    let bytes = vec![7u8; 500 * 1024];
    std::fs::write(&a, &bytes).unwrap();
    std::fs::write(&b, &bytes).unwrap();

    let records = vec![record(&a), record(&b)];

    let quick = detect(&records, MatchMode::Quick);
    assert!(
        quick.groups.is_empty(),
        "the quick way looks at the name, and the names are not the same"
    );

    let result = detect(&records, MatchMode::Sampled);
    assert_eq!(result.groups.len(), 1, "the renamed copy was not found");
    assert_eq!(result.groups[0].members.len(), 2);

    for member in &result.groups[0].members {
        assert_eq!(
            member.verification,
            Verification::Verified,
            "a file of the sampled way is confirmed, and not a suspect"
        );
    }

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_sampled_way_tells_files_that_differ_apart() {
    // Two files of the same size whose head and tail are the same but
    // whose middle is not. The sample cannot tell them apart, and the
    // whole hash does.
    let dir = temp_dir("sampled-different");
    let a = dir.join("one.bin");
    let b = dir.join("two.bin");

    let mut first = vec![1u8; 500 * 1024];
    first[250 * 1024] = 2;
    let mut second = vec![1u8; 500 * 1024];
    second[250 * 1024] = 3;

    std::fs::write(&a, &first).unwrap();
    std::fs::write(&b, &second).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Sampled);

    assert!(
        result.groups.is_empty(),
        "two files whose middle differs are not duplicates"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn the_sampled_way_reads_little_of_the_files_it_can_leave_alone() {
    // A file whose size is alone on the disk is not read at all.
    let dir = temp_dir("sampled-lonely");
    let a = dir.join("one.bin");
    let b = dir.join("two.bin");
    std::fs::write(&a, vec![1u8; 500 * 1024]).unwrap();
    std::fs::write(&b, vec![2u8; 700 * 1024]).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Sampled);

    assert!(result.groups.is_empty());
    assert_eq!(
        result.stats.partial_bytes, 0,
        "a file whose size is alone on the disk must not be read"
    );

    let _ = std::fs::remove_dir_all(&dir);
}

// ------------------------------------------------------------------ safety

#[test]
fn a_suspect_is_not_removed_when_its_bytes_are_different() {
    let dir = temp_dir("safety");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    std::fs::write(&a, vec![1u8; 500 * 1024]).unwrap();
    std::fs::write(&b, vec![2u8; 500 * 1024]).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Quick);
    let groups = result.groups.clone();
    assert_eq!(groups.len(), 1);

    let selected: HashSet<(u64, PathBuf)> = groups[0]
        .members
        .iter()
        .skip(1)
        .map(|member| (groups[0].id, member.path.clone()))
        .collect();

    let authorisation = sift_core::safety::CleanupAuthorisation::new(&[(0, None, 0)]);
    let volumes = &[(
        0,
        sift_core::volume::VolumeIdentity {
            uuid: None,
            device: 0,
            mount: "/".into(),
            fs_type: "apfs".into(),
            read_only: false,
            capacity: Some(0),
            free_space: Some(0),
        },
    )];

    let plan = sift_core::safety::plan_cleanup(
        &groups,
        &selected,
        &authorisation,
        volumes,
        &HashSet::from([0]),
        &HashMap::new(),
        None,
    );

    assert!(
        plan.targets.is_empty(),
        "a file that is not really a copy must not be a target"
    );
    assert_eq!(plan.refusals.len(), 1, "the refusal must be reported");

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn a_suspect_is_removed_when_its_bytes_are_the_same() {
    let dir = temp_dir("safety-ok");
    let a = dir.join("movie.mp4");
    let b = dir.join("movie (1).mp4");
    let bytes = vec![1u8; 500 * 1024];
    std::fs::write(&a, &bytes).unwrap();
    std::fs::write(&b, &bytes).unwrap();

    let records = vec![record(&a), record(&b)];
    let result = detect(&records, MatchMode::Quick);
    let groups = result.groups.clone();

    let selected: HashSet<(u64, PathBuf)> = groups[0]
        .members
        .iter()
        .skip(1)
        .map(|member| (groups[0].id, member.path.clone()))
        .collect();

    let authorisation = sift_core::safety::CleanupAuthorisation::new(&[(0, None, 0)]);
    let volumes = &[(
        0,
        sift_core::volume::VolumeIdentity {
            uuid: None,
            device: 0,
            mount: "/".into(),
            fs_type: "apfs".into(),
            read_only: false,
            capacity: Some(0),
            free_space: Some(0),
        },
    )];

    let plan = sift_core::safety::plan_cleanup(
        &groups,
        &selected,
        &authorisation,
        volumes,
        &HashSet::from([0]),
        &HashMap::new(),
        None,
    );

    assert_eq!(plan.targets.len(), 1, "the copy should be a target");
    assert!(plan.refusals.is_empty());

    let _ = std::fs::remove_dir_all(&dir);
}
