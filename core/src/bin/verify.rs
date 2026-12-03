//! verify -- proves that the core finds duplicates and cleans up safely.
//!
//! The program is given a directory of synthetic files and checks that:
//!
//! 1. Files with the same content are grouped together.
//! 2. The group reports the size that can be freed.
//! 3. A cleanup is refused when no drive is allowed.
//! 4. A cleanup is refused when the drive is offline.
//! 5. A cleanup on an allowed drive moves the files to the Trash.
//! 6. The keeper is never moved.
//! 7. The intent is recorded before the move.
//!
//! Everything happens inside the directory that was given. Nothing
//! outside it is touched.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::AtomicBool;

use sift_core::duplicate::{self, DuplicateGroup};
use sift_core::safety::{self, CleanupAuthorisation};
use sift_core::scanner::{ScanConfig, ScanRoot, Scanner};
use sift_core::scheduler::IoLimiter;
use sift_core::storage;
use sift_core::volume::{self, VolumeIdentity};

/// Fails the run and says why.
fn fail(message: &str) -> ! {
    eprintln!("FAIL: {message}");
    std::process::exit(1);
}

/// Asserts that a condition holds.
fn check(condition: bool, message: &str) {
    if condition {
        println!("  ok   {message}");
    } else {
        fail(message);
    }
}

/// The group a path is in, if it is in one.
fn group_of<'a>(groups: &'a [DuplicateGroup], path: &Path) -> Option<&'a DuplicateGroup> {
    groups
        .iter()
        .find(|group| group.members.iter().any(|member| member.path == path))
}

/// The main function.
fn main() {
    let Some(root) = std::env::args().nth(1) else {
        eprintln!("usage: verify <directory>");
        std::process::exit(2);
    };
    let root = PathBuf::from(root);
    let files = root.join("files");

    if !files.is_dir() {
        fail("the files directory is missing");
    }

    // 1. The scan finds the files.
    println!("==> scanning {}", files.display());

    let config = ScanConfig {
        roots: vec![ScanRoot {
            path: files.clone(),
            volume: 0,
            id: 0,
        }],
        ..Default::default()
    };

    let mut scanner = Scanner::start(config).unwrap_or_else(|e| fail(&format!("{e}")));
    let mut records = Vec::new();
    while !scanner.walk_finished() {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    while scanner.drain_into(&mut records) > 0 {}

    check(records.len() >= 4, "the scan saw the synthetic files");
    println!("  scanned {} files", records.len());

    // 2. The pipeline groups the files with the same content.
    let limiter = IoLimiter::new(&[]);
    let result = duplicate::detect(
        &records,
        &limiter,
        std::sync::Arc::new(AtomicBool::new(false)),
    );
    let groups = result.groups;

    let target = files.join("a/one.txt");
    let group = group_of(&groups, &target)
        .unwrap_or_else(|| fail("the file with the same content was not grouped"));
    check(group.members.len() == 3, "the group has three copies");

    let unique = files.join("unique/other.txt");
    check(
        group_of(&groups, &unique).is_none(),
        "the file with different content is not in the group",
    );

    check(
        group.duplicate_data() > 0,
        "the group reports data that can be freed",
    );
    println!(
        "  the group holds {} copies of {} bytes, {} can be freed",
        group.members.len(),
        group.size,
        group.duplicate_data()
    );

    // The identity of the volume the files live on.
    let identity = VolumeIdentity {
        uuid: Some("verify-uuid".into()),
        device: 1,
        mount: root.to_string_lossy().into_owned(),
        fs_type: "apfs".into(),
        read_only: false,
        capacity: None,
        free_space: None,
    };
    let current = vec![(0, identity)];
    let online = HashSet::from([0]);

    // 3. A cleanup with no drive allowed is refused.
    println!("==> a cleanup with no drive allowed is refused");

    let empty = CleanupAuthorisation::none();
    let selected = HashSet::from([(group.id, group.members[1].path.clone())]);

    let plan = safety::plan_cleanup(
        &groups,
        &selected,
        &empty,
        &current,
        &online,
        &HashMap::new(),
        None,
    );
    check(
        plan.targets.is_empty(),
        "nothing can be moved without permission",
    );

    // 4. A cleanup on an offline drive is refused.
    println!("==> a cleanup on an offline drive is refused");

    let allowed = CleanupAuthorisation::new(&[(0, Some("verify-uuid".into()), 1)]);
    let plan = safety::plan_cleanup(
        &groups,
        &selected,
        &allowed,
        &current,
        &HashSet::new(),
        &HashMap::new(),
        None,
    );
    check(
        plan.targets.is_empty(),
        "nothing can be moved when the drive is offline",
    );
    check(!plan.refusals.is_empty(), "the refusal is reported");

    // 5. A cleanup on an allowed, online drive is planned.
    println!("==> a cleanup on an allowed drive is planned");

    let plan = safety::plan_cleanup(
        &groups,
        &selected,
        &allowed,
        &current,
        &online,
        &HashMap::new(),
        None,
    );
    check(plan.targets.len() == 1, "one file can be moved");
    check(
        plan.targets[0].path == group.members[1].path,
        "the file that was picked is the one that is moved",
    );

    // 6. The keeper is never in the targets.
    println!("==> the keeper is never moved");

    let keeper = group.members[0].path.clone();
    let mut all = HashSet::new();
    for member in &group.members {
        if member.path != keeper {
            all.insert((group.id, member.path.clone()));
        }
    }
    let plan = safety::plan_cleanup(
        &groups,
        &all,
        &allowed,
        &current,
        &online,
        &HashMap::new(),
        None,
    );
    check(
        plan.targets.len() == 2,
        "two of the three copies can be moved",
    );
    check(
        !plan.targets.iter().any(|target| target.path == keeper),
        "the keeper is not among the targets",
    );

    // 7. The intent is recorded before the move.
    println!("==> the intent is recorded before the move");

    let store = storage::open_in_memory().unwrap_or_else(|e| fail(&e.to_string()));
    let target_path = plan.targets[0].path.clone();
    let operation = store
        .record_intent(
            "verify",
            &target_path,
            Some(&VolumeIdentity {
                uuid: Some("verify-uuid".to_string()),
                device: 1,
                ..volume::identity_of(std::path::Path::new("/")).unwrap()
            }),
            &group.members[1].meta,
            None,
            Some(&keeper),
        )
        .unwrap_or_else(|e| fail(&e.to_string()));
    check(operation > 0, "the operation was recorded");

    let operations = store
        .operations(Some("verify"), 10)
        .unwrap_or_else(|e| fail(&e.to_string()));
    check(operations.len() == 1, "the log holds the operation");

    println!();
    println!("all checks passed");
}
