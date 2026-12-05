//! Where the memory of a scan goes.
//!
//!   cargo run --release --example bench_mem /Applications

use sift_core::duplicate::{self, MatchMode};
use sift_core::scheduler::IoLimiter;
use sift_core::scanner::{self, ScanConfig, ScanRoot};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Instant;

/// The resident memory of this process, in bytes.
fn resident() -> u64 {
    let output = std::process::Command::new("ps")
        .args(["-o", "rss=", "-p", &std::process::id().to_string()])
        .output();
    output
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .and_then(|s| s.trim().parse::<u64>().ok())
        .map(|kb| kb * 1024)
        .unwrap_or(0)
}

fn main() {
    let target = std::env::args().nth(1).unwrap();
    let config = ScanConfig {
        roots: vec![ScanRoot { path: target.clone().into(), volume: 0, id: 0 }],
        ..Default::default()
    };

    let before = resident();
    let start = Instant::now();
    let (records, _) = scanner::scan_blocking(&config);
    let walk = start.elapsed().as_secs_f64();
    let after_walk = resident();

    println!("walk {:.2}s  {} files  memory {:.1} MB", walk, records.len(),
        (after_walk - before) as f64 / 1e6);

    // What one record costs.
    println!("sizeof(FileRecord) = {}", std::mem::size_of::<scanner::FileRecord>());
    println!("sizeof(FileMeta)   = {}", std::mem::size_of::<sift_core::metadata::FileMeta>());
    println!("bytes of paths     = {}",
        records.iter().map(|r| r.path.as_os_str().len()).sum::<usize>());

    // The stage the pipeline builds: one entry per file.
    let mut by_size: HashMap<u64, usize> = HashMap::new();
    for r in &records {
        if r.meta.size == 0 { continue; }
        *by_size.entry(r.meta.size).or_default() += 1;
    }
    let shared: usize = by_size.values().filter(|c| **c >= 2).sum();
    println!("files sharing a size: {shared} of {}", records.len());
    drop(by_size);

    let limiter = IoLimiter::default();
    let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));

    for mode in [MatchMode::Quick, MatchMode::Sampled, MatchMode::Precise] {
        let before = resident();
        // The groups are handed over and are not kept, which is how the
        // scan itself works.
        let mut groups = 0usize;
        let mut members = 0usize;
        duplicate::detect_with_sink(
            &records,
            &limiter,
            cancel.clone(),
            mode,
            &mut |group| {
                groups += 1;
                members += group.members.len();
            },
        );
        let after = resident();

        println!("{:?} {:.2}s  groups {}  members {}  memory +{:.1} MB",
            mode,
            start.elapsed().as_secs_f64(),
            groups,
            members,
            (after - before) as f64 / 1e6);
    }
}
