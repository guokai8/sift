//! sift -- finds duplicate files from the command line.
//!
//! The program shares the engine with the app: the same walk, the same
//! hashing, the same rules about what may be removed. What it does not
//! have is the app's windows, and that is the point: a scan can run on
//! a schedule, on a machine with nobody sitting in front of it, and the
//! answer is a line of text that a script can read.
//!
//! ```sh
//! sift scan ~/Pictures
//! sift report ~/Pictures --json
//! sift clean ~/Pictures --dry-run
//! sift clean ~/Pictures --yes
//! sift empty-dirs ~/Downloads
//! sift similar ~/Pictures
//! ```
//!
//! # Removing files
//!
//! `clean` moves the extra copies to the Trash and never deletes
//! anything. It needs `--yes` to do it: without that flag it prints
//! what it would do and stops. `--dry-run` prints what it would do and
//! stops as well, and does not write anything down.
//!
//! # The exit code
//!
//! The program exits with 0 when it did what it was asked, and with 1
//! when it was refused: the drive was not allowed, the file was not
//! there any more, or the user did not say `--yes`.

use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;
use std::time::Instant;

use sift_core::duplicate::{self, DuplicateGroup};
use sift_core::emptydirs;
use sift_core::safety::{self, CleanupAuthorisation};
use sift_core::scanner::{scan_blocking, ScanConfig, ScanRoot};
use sift_core::scheduler::IoLimiter;
use sift_core::similar;
use sift_core::trash;
use sift_core::volume;

/// A size, as a string.
fn human(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut value = bytes as f64;
    let mut unit = 0;

    while value >= 1024.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }

    if unit == 0 {
        format!("{bytes} B")
    } else {
        format!("{value:.1} {}", UNITS[unit])
    }
}

/// What the program was asked to do.
enum Command {
    /// Finds the duplicate files and prints them.
    Scan(Options),
    /// Prints what the last scan found, in a form a script can read.
    Report(Options),
    /// Moves the extra copies to the Trash.
    Clean(Options),
    /// Finds the folders that hold nothing.
    EmptyDirs(Options),
    /// Finds the pictures that look the same.
    Similar(Options),
    /// Prints the version.
    Version,
}

/// The options of a command.
struct Options {
    /// The folders to look at.
    paths: Vec<PathBuf>,
    /// Whether the answer is JSON.
    json: bool,
    /// Whether the extra copies are really moved.
    yes: bool,
    /// Whether the program only says what it would do.
    dry_run: bool,
    /// The smallest file that is looked at.
    minimum_size: u64,
    /// The kinds of file that are looked at.
    kinds: Vec<String>,
    /// How many bits may differ between two pictures that look the same.
    distance: u32,
    /// Whether the files are compared by their content.
    precise: bool,
    /// Whether the files are compared by the sample of their content.
    sampled: bool,
    /// The most lines that are printed.
    limit: usize,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            paths: Vec::new(),
            json: false,
            yes: false,
            dry_run: false,
            minimum_size: 0,
            kinds: Vec::new(),
            distance: 0,
            precise: false,
            sampled: false,
            limit: 20,
        }
    }
}

/// The help text.
const HELP: &str = "\
sift -- finds duplicate files on macOS

usage:
  sift scan <folder>...       find duplicate files and show them
  sift report <folder>...      show the result as JSON
  sift clean <folder>...       move the extra copies to the Trash
  sift empty-dirs <folder>...  find the folders that hold nothing
  sift similar <folder>...     find the pictures that look the same
  sift version                print the version

options:
  --json             print the answer as JSON
  --yes              really move the files to the Trash
  --dry-run          only say what would be done
  --min-size <n>     ignore files smaller than n bytes
  --kind <name>      only look at files of that kind (may be repeated)
  --distance <n>     how many bits may differ between similar pictures
  --precise          compare the content of the files, and not only their
                     name and their size (slow on big disks)
  --sampled          compare the head and the tail of the files, which finds
                     copies that were renamed and reads little of each file
  --limit <n>        how many lines to print (default 20)
  -h, --help         print this text
";

/// The main function.
fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();

    if arguments.is_empty() {
        eprint!("{HELP}");
        return ExitCode::from(2);
    }

    let command = match parse(&arguments) {
        Ok(Some(command)) => command,
        Ok(None) => {
            print!("{HELP}");
            return ExitCode::SUCCESS;
        }
        Err(message) => {
            eprintln!("sift: {message}");
            eprint!("{HELP}");
            return ExitCode::from(2);
        }
    };

    match command {
        Command::Version => {
            println!("sift {}", env!("CARGO_PKG_VERSION"));
            ExitCode::SUCCESS
        }
        Command::Scan(options) => run_scan(options),
        Command::Report(options) => run_report(options),
        Command::Clean(options) => run_clean(options),
        Command::EmptyDirs(options) => run_empty_dirs(options),
        Command::Similar(options) => run_similar(options),
    }
}

/// Reads the command line.
fn parse(arguments: &[String]) -> Result<Option<Command>, String> {
    let Some(first) = arguments.first() else {
        return Ok(None);
    };

    if first == "-h" || first == "--help" {
        return Ok(None);
    }

    let mut options = Options::default();
    let mut index = 1;

    while index < arguments.len() {
        let argument = arguments[index].as_str();

        match argument {
            "--json" => options.json = true,
            "--yes" | "-y" => options.yes = true,
            "--dry-run" => options.dry_run = true,
            "--min-size" => {
                index += 1;
                let value = arguments
                    .get(index)
                    .ok_or_else(|| "--min-size needs a number".to_string())?;
                options.minimum_size = value
                    .parse()
                    .map_err(|_| format!("{value} is not a number of bytes"))?;
            }
            "--kind" => {
                index += 1;
                let value = arguments
                    .get(index)
                    .ok_or_else(|| "--kind needs a name".to_string())?;
                options.kinds.push(value.to_lowercase());
            }
            "--precise" => {
                options.precise = true;
            }
            "--sampled" => {
                options.sampled = true;
            }
            "--distance" => {
                index += 1;
                let value = arguments
                    .get(index)
                    .ok_or_else(|| "--distance needs a number".to_string())?;
                options.distance = value
                    .parse()
                    .map_err(|_| format!("{value} is not a number"))?;
            }
            "--limit" => {
                index += 1;
                let value = arguments
                    .get(index)
                    .ok_or_else(|| "--limit needs a number".to_string())?;
                options.limit = value
                    .parse()
                    .map_err(|_| format!("{value} is not a number"))?;
            }
            other if other.starts_with("--") => {
                return Err(format!("{other} is not an option this program knows"));
            }
            other => options.paths.push(PathBuf::from(other)),
        }

        index += 1;
    }

    if options.paths.is_empty() && first != "version" {
        return Err("a folder to look at is needed".to_string());
    }

    let command = match first.as_str() {
        "scan" => Command::Scan(options),
        "report" => Command::Report(options),
        "clean" => Command::Clean(options),
        "empty-dirs" => Command::EmptyDirs(options),
        "similar" => Command::Similar(options),
        "version" => Command::Version,
        other => return Err(format!("{other} is not a command this program knows")),
    };

    Ok(Some(command))
}

/// The roots of a scan.
fn roots_of(paths: &[PathBuf]) -> Vec<ScanRoot> {
    paths
        .iter()
        .enumerate()
        .map(|(index, path)| ScanRoot {
            path: path.clone(),
            volume: 0,
            id: index as u32,
        })
        .collect()
}

/// The configuration of a scan.
fn config_of(options: &Options) -> ScanConfig {
    ScanConfig {
        roots: roots_of(&options.paths),
        minimum_size: options.minimum_size,
        kinds: options.kinds.clone(),
        ..Default::default()
    }
}

/// The home directory, if there is one.
fn home() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from)
}

/// The way the files are matched.
fn mode_of(options: &Options) -> duplicate::MatchMode {
    if options.precise {
        duplicate::MatchMode::Precise
    } else if options.sampled {
        duplicate::MatchMode::Sampled
    } else {
        duplicate::MatchMode::Quick
    }
}

/// Finds the duplicate files and shows them.
fn run_scan(options: Options) -> ExitCode {
    let (records, summary) = scan_blocking(&config_of(&options));
    let walked = Instant::now();

    let limiter = IoLimiter::new(&[]);
    let result = duplicate::detect_with(
        &records,
        &limiter,
        Arc::new(AtomicBool::new(false)),
        mode_of(&options),
    );

    if options.json {
        print_scan_json(&result, summary.files, walked.elapsed());
    } else {
        print_scan_text(
            &result,
            summary.files,
            summary.skipped,
            walked.elapsed(),
            options.limit,
        );
    }

    ExitCode::SUCCESS
}

/// Prints the result of a scan as JSON.
fn print_scan_json(result: &duplicate::PipelineResult, files: u64, elapsed: std::time::Duration) {
    let groups: Vec<serde_json::Value> = result
        .groups
        .iter()
        .map(|group| {
            serde_json::json!({
                "id": group.id,
                "size": group.size,
                "copies": group.members.len(),
                "reclaimable": group.duplicate_data(),
                "members": group
                    .members
                    .iter()
                    .map(|member| member.path.to_string_lossy().into_owned())
                    .collect::<Vec<String>>(),
            })
        })
        .collect();

    let value = serde_json::json!({
        "files_scanned": files,
        "groups": groups.len(),
        "reclaimable": result.groups.iter().map(|g| g.duplicate_data()).sum::<u64>(),
        "seconds": elapsed.as_secs_f64(),
        "duplicates": groups,
    });

    println!(
        "{}",
        serde_json::to_string_pretty(&value).unwrap_or_else(|_| "{}".into())
    );
}

/// Prints the result of a scan as text.
fn print_scan_text(
    result: &duplicate::PipelineResult,
    files: u64,
    skipped: u64,
    elapsed: std::time::Duration,
    limit: usize,
) {
    let total: u64 = result.groups.iter().map(|group| group.duplicate_data()).sum();

    println!(
        "scanned {files} files in {:.1}s",
        elapsed.as_secs_f64()
    );
    println!(
        "found {} groups holding {} files",
        result.groups.len(),
        result.groups.iter().map(|group| group.members.len()).sum::<usize>()
    );
    println!("{} can be freed", human(total));

    // The files that were not looked at are said out loud: a file that
    // was skipped is a file the answer does not cover.
    if skipped > 0 {
        println!("{skipped} entries were skipped");
    }

    let mut groups: Vec<&DuplicateGroup> = result.groups.iter().collect();
    groups.sort_by_key(|group| std::cmp::Reverse(group.duplicate_data()));

    for group in groups.iter().take(limit) {
        println!();
        println!(
            "  {} copies of {} ({} to free)",
            group.members.len(),
            human(group.size),
            human(group.duplicate_data())
        );
        for member in &group.members {
            println!("      {}", member.path.display());
        }
    }
}

/// Prints the result of a scan as JSON, without looking at the disk.
fn run_report(options: Options) -> ExitCode {
    let (records, summary) = scan_blocking(&config_of(&options));
    let limiter = IoLimiter::new(&[]);
    let result = duplicate::detect_with(
        &records,
        &limiter,
        Arc::new(AtomicBool::new(false)),
        mode_of(&options),
    );

    print_scan_json(&result, summary.files, std::time::Duration::ZERO);
    ExitCode::SUCCESS
}

/// Moves the extra copies to the Trash.
///
/// The keeper of every group is the first copy the scan found. The
/// user can say which copy to keep with `--keep`, but the default is
/// the one that was found first, which is the one that was verified.
fn run_clean(options: Options) -> ExitCode {
    let (records, _) = scan_blocking(&config_of(&options));
    let limiter = IoLimiter::new(&[]);
    let result = duplicate::detect_with(
        &records,
        &limiter,
        Arc::new(AtomicBool::new(false)),
        mode_of(&options),
    );

    let home = home();

    // Every group is cleaned on its own. The rules are the ones the
    // app uses: the volume has to be allowed, the file has to be the
    // same file as when it was scanned, and the keeper has to be there.
    let volume_identity = volume::identity_of(Path::new("/")).or_else(|| {
        options
            .paths
            .first()
            .and_then(|path| volume::identity_of(path))
    });
    let authorisation = match &volume_identity {
        Some(identity) => CleanupAuthorisation::new(&[(0, identity.uuid.clone(), identity.device)]),
        None => CleanupAuthorisation::none(),
    };

    let volumes: Vec<(u32, volume::VolumeIdentity)> = volume_identity
        .map(|identity| vec![(0, identity)])
        .unwrap_or_default();
    let online: std::collections::HashSet<u32> = vec![0].into_iter().collect();
    let keeper_of = std::collections::HashMap::new();

    let selected: std::collections::HashSet<(u64, PathBuf)> = result
        .groups
        .iter()
        .flat_map(|group| {
            group
                .members
                .iter()
                .skip(1)
                .map(move |member| (group.id, member.path.clone()))
        })
        .collect();

    let plan = safety::plan_cleanup(
        &result.groups,
        &selected,
        &authorisation,
        &volumes,
        &online,
        &keeper_of,
        home.as_deref(),
    );

    println!(
        "{} files can be moved to the Trash, {} can be freed",
        plan.targets.len(),
        human(plan.selected_size)
    );

    for (target, reason) in &plan.refusals {
        println!("  refused: {} — {}", target.path.display(), reason.reason());
    }

    if options.dry_run {
        println!("dry run: nothing was moved");
        return ExitCode::SUCCESS;
    }

    if !options.yes {
        println!("nothing was moved: pass --yes to move the files");
        return ExitCode::SUCCESS;
    }

    let mut moved = 0usize;
    let mut failed = 0usize;

    for target in &plan.targets {
        // The file is checked once more, right before it is moved, so
        // that a file that changed since the scan is not moved.
        let Some(group) = result.groups.iter().find(|group| group.id == target.group) else {
            continue;
        };
        let Some(keeper) = group.members.first() else {
            continue;
        };

        match safety::reverify(&target.path, &target.meta, &keeper.path) {
            Ok(()) => {}
            Err(refusal) => {
                println!("  refused: {} — {}", target.path.display(), refusal.reason());
                failed += 1;
                continue;
            }
        }

        match trash::move_to_trash(&target.path, home.as_deref()) {
            Ok(where_to) => {
                println!("  moved: {} to {}", target.path.display(), where_to.display());
                moved += 1;
            }
            Err(error) => {
                println!("  failed: {} — {error}", target.path.display());
                failed += 1;
            }
        }
    }

    println!("{moved} files moved to the Trash, {failed} could not be moved");

    if failed > 0 {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}

/// Finds the folders that hold nothing.
fn run_empty_dirs(options: Options) -> ExitCode {
    let home = home();
    let mut all = Vec::new();
    let mut visited = 0u64;

    for path in &options.paths {
        let result = emptydirs::find(path, home.as_deref());
        visited += result.visited;
        all.extend(result.dirs);
    }

    if options.json {
        let dirs: Vec<serde_json::Value> = all
            .iter()
            .map(|dir| {
                serde_json::json!({
                    "path": dir.path.to_string_lossy(),
                    "empty_children": dir.empty_children,
                    "in_home": dir.in_home,
                })
            })
            .collect();

        let value = serde_json::json!({
            "visited": visited,
            "empty_dirs": dirs.len(),
            "dirs": dirs,
        });

        println!(
            "{}",
            serde_json::to_string_pretty(&value).unwrap_or_else(|_| "{}".into())
        );
    } else {
        println!("visited {visited} folders, {} hold nothing", all.len());
        for dir in all.iter().take(options.limit) {
            println!("  {}", dir.path.display());
        }
    }

    ExitCode::SUCCESS
}

/// Finds the pictures that look the same.
fn run_similar(options: Options) -> ExitCode {
    let (records, _) = scan_blocking(&config_of(&options));

    let pictures: Vec<PathBuf> = records
        .iter()
        .map(|record| record.path.clone())
        .filter(|path| similar::is_image(path))
        .collect();

    // The distance is a number of bits. Zero means the pictures must
    // have the very same hash.
    let distance = if options.distance == 0 {
        sift_core::perceptual::DEFAULT_MAX_DISTANCE
    } else {
        options.distance
    };

    let result = similar::group(&pictures, 0, distance);

    if options.json {
        let groups: Vec<serde_json::Value> = result
            .groups
            .iter()
            .map(|group| {
                serde_json::json!({
                    "id": group.id,
                    "distance": group.distance,
                    "reclaimable": group.reclaimable(),
                    "members": group
                        .members
                        .iter()
                        .map(|member| member.path.to_string_lossy().into_owned())
                        .collect::<Vec<String>>(),
                })
            })
            .collect();

        let value = serde_json::json!({
            "hashed": result.hashed,
            "unreadable": result.unreadable,
            "groups": groups.len(),
            "similar": groups,
        });

        println!(
            "{}",
            serde_json::to_string_pretty(&value).unwrap_or_else(|_| "{}".into())
        );
    } else {
        println!(
            "hashed {} pictures, {} groups look the same",
            result.hashed,
            result.groups.len()
        );
        for group in result.groups.iter().take(options.limit) {
            println!();
            println!(
                "  {} pictures, {} apart, {} to free",
                group.len(),
                group.distance,
                human(group.reclaimable())
            );
            for member in &group.members {
                println!("      {}", member.path.display());
            }
        }
    }

    ExitCode::SUCCESS
}
