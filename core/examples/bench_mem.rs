//! The memory and the speed of the two ways of matching.
//!
//! The numbers of PERFORMANCE.md come from this example:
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
    // The value is read from the kernel, and it is the number of pages
    // that are really in use.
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

    let limiter = IoLimiter::default();
    let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));

    // The candidates that share a size.
    let mut by_size: HashMap<u64, usize> = HashMap::new();
    for r in &records {
        if r.meta.size == 0 { continue; }
        *by_size.entry(r.meta.size).or_default() += 1;
    }
    let candidate_files: usize = by_size.values().filter(|&&n| n >= 2).sum();
    println!("files that share a size: {candidate_files}");

    for mode in [MatchMode::Quick, MatchMode::Precise] {
        let before = resident();
        let start = Instant::now();

        // The memory is watched from another thread while the pipeline
        // runs, so that the peak is seen.
        let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
        let peak = std::sync::Arc::new(std::sync::atomic::AtomicU64::new(0));
        {
            let stop = stop.clone();
            let peak = peak.clone();
            std::thread::spawn(move || {
                while !stop.load(std::sync::atomic::Ordering::Relaxed) {
                    let now = resident();
                    let mut old = peak.load(std::sync::atomic::Ordering::Relaxed);
                    while now > old {
                        match peak.compare_exchange(old, now,
                            std::sync::atomic::Ordering::Relaxed,
                            std::sync::atomic::Ordering::Relaxed) {
                            Ok(_) => break,
                            Err(current) => old = current,
                        }
                    }
                    std::thread::sleep(std::time::Duration::from_millis(2));
                }
            });
        }

        let result = duplicate::detect_with(&records, &limiter, cancel.clone(), mode);
        stop.store(true, std::sync::atomic::Ordering::Relaxed);
        std::thread::sleep(std::time::Duration::from_millis(20));

        let elapsed = start.elapsed().as_secs_f64();
        let after = resident();
        let peak_value = peak.load(std::sync::atomic::Ordering::Relaxed);
        let read = result.stats.partial_bytes + result.stats.compare_bytes + result.stats.full_bytes;
        println!(
            "{:?} {:.2}s  groups {}  memory +{:.1} MB  peak +{:.1} MB  read {:.2} GB",
            mode, elapsed, result.groups.len(),
            (after.saturating_sub(before)) as f64 / 1e6,
            (peak_value.saturating_sub(before)) as f64 / 1e6,
            read as f64 / 1e9
        );
        println!("   partial {:.2} GB  compare {:.2} GB  full {:.2} GB",
            result.stats.partial_bytes as f64/1e9,
            result.stats.compare_bytes as f64/1e9,
            result.stats.full_bytes as f64/1e9);
    }
}
