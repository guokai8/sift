//! Running a scan on a schedule.
//!
//! The app can be left open, but a machine that is awake at night and
//! asleep at noon is not. The scan is therefore given to launchd, the
//! system that starts everything else on the Mac, and it runs whether
//! the app is open or not.
//!
//! The agent is a small file in `~/Library/LaunchAgents`. It says which
//! program to run, when to run it, and where its output goes. The file
//! is written by this module and removed by it, so that the user never
//! has to edit it by hand.
//!
//! The agent runs the command line program and writes what it found to
//! a log. It never removes anything on its own: the clean command needs
//! `--yes`, and the agent never passes it. What the agent does is find
//! the duplicates and write down where they are, so that the app has
//! something to show when it is opened.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// The name of the agent.
///
/// The name says what the agent does and who it belongs to, so that it
/// is clear in the user's list of background items.
pub const AGENT_LABEL: &str = "com.sift.scan";

/// How often the scan runs.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Schedule {
    /// Every hour.
    Hourly,
    /// Every day, at a given hour.
    Daily(u8),
    /// Every week, on a given weekday.
    Weekly(u8),
}

impl Schedule {
    /// The starting interval of the agent.
    ///
    /// The agent is told when to start, and how often to repeat itself.
    /// The interval is what makes it repeat; the start is what makes it
    /// wait for the right time of day first.
    pub fn start_interval(&self) -> String {
        match self {
            Schedule::Hourly => "3600".to_string(),
            Schedule::Daily(_) => "86400".to_string(),
            Schedule::Weekly(_) => "604800".to_string(),
        }
    }

    /// The hour of the day the agent starts at, for the schedules that
    /// have one.
    pub fn hour(&self) -> Option<u8> {
        match self {
            Schedule::Hourly => None,
            Schedule::Daily(hour) => Some(*hour),
            Schedule::Weekly(_) => Some(3),
        }
    }
}

/// The settings of the scheduled scan.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScheduleSettings {
    /// The folders that are scanned.
    pub paths: Vec<String>,
    /// How often the scan runs.
    pub schedule: Schedule,
    /// The hour of the day the scan starts at.
    pub hour: u8,
    /// The weekday the scan starts on, for the weekly schedule.
    pub weekday: u8,
    /// Whether the agent is loaded.
    pub enabled: bool,
}

impl Default for ScheduleSettings {
    fn default() -> Self {
        Self {
            paths: Vec::new(),
            schedule: Schedule::Daily(3),
            hour: 3,
            weekday: 0,
            enabled: false,
        }
    }
}

/// The folder the agents live in.
pub fn agents_dir(home: &Path) -> PathBuf {
    home.join("Library").join("LaunchAgents")
}

/// The file of the agent.
pub fn agent_path(home: &Path) -> PathBuf {
    agents_dir(home).join(format!("{AGENT_LABEL}.plist"))
}

/// The file the output of the scan is written to.
pub fn log_path(home: &Path) -> PathBuf {
    home.join("Library")
        .join("Logs")
        .join("Sift")
        .join("scheduled-scan.log")
}

/// The file the results of the scan are written to.
pub fn report_path(home: &Path) -> PathBuf {
    home.join("Library")
        .join("Application Support")
        .join("Sift")
        .join("scheduled-scan.json")
}

/// The path of the command line program.
///
/// The program is looked for in the place the app was installed, and
/// then in the places it could have been installed. A program that is
/// not there is not a reason to fail: the agent is simply not written,
/// and the user is told that the command line program is missing.
pub fn find_cli() -> Option<PathBuf> {
    let candidates = [
        PathBuf::from("/usr/local/bin/sift"),
        PathBuf::from("/opt/homebrew/bin/sift"),
        PathBuf::from(
            "/Applications/Sift.app/Contents/Helpers/sift",
        ),
    ];

    candidates
        .into_iter()
        .find(|candidate| candidate.is_file())
}

/// The contents of the agent's file.
///
/// The file is a property list in the old ASCII form, which is what
/// launchd reads and what a person can read. The XML form would need
/// escaping that is easy to get wrong, and the old form is what every
/// tool on the Mac still writes.
pub fn agent_plist(settings: &ScheduleSettings, cli: &Path, home: &Path) -> String {
    let log = log_path(home);

    let arguments = format!(
        "        <string>{}</string>\n        <string>scan</string>\n{}        <string>--json</string>\n",
        cli.display(),
        settings
            .paths
            .iter()
            .map(|path| format!("        <string>{}</string>\n", escape(path)))
            .collect::<String>()
    );

    // The agent is told when to start, and how often to repeat itself.
    // The two are told in different ways: an hourly agent repeats by
    // the clock, and a daily or a weekly one waits for the right moment
    // of the day or of the week.
    let timing = match settings.schedule {
        Schedule::Hourly => format!(
            "    <key>StartInterval</key>\n    <integer>{interval}</integer>\n",
            interval = settings.schedule.start_interval()
        ),
        Schedule::Daily(_) => format!(
            "    <key>StartCalendarInterval</key>\n    <dict>\n        <key>Hour</key>\n        <integer>{hour}</integer>\n    </dict>\n",
            hour = settings.hour
        ),
        Schedule::Weekly(_) => format!(
            "    <key>StartCalendarInterval</key>\n    <dict>\n        <key>Weekday</key>\n        <integer>{day}</integer>\n        <key>Hour</key>\n        <integer>{hour}</integer>\n    </dict>\n",
            day = settings.weekday,
            hour = settings.hour
        ),
    };

    format!(
        r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>{label}</string>
    <key>ProgramArguments</key>
    <array>
{arguments}    </array>
{timing}    <key>RunAtLoad</key>
    <false/>
    <key>StandardOutPath</key>
    <string>{log}</string>
    <key>StandardErrorPath</key>
    <string>{log}</string>
    <key>ProcessType</key>
    <string>Background</string>
    <key>LowPriorityIO</key>
    <true/>
    <key>Nice</key>
    <integer>5</integer>
</dict>
</plist>
"#,
        label = AGENT_LABEL,
        arguments = arguments,
        timing = timing,
        log = log.display(),
    )
}

/// Escapes the characters that have a meaning in a property list.
fn escape(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

/// What happened when the agent was installed or removed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum InstallResult {
    /// The agent was written and loaded.
    Installed(PathBuf),
    /// The agent was removed.
    Removed,
    /// The agent was already there and is as it should be.
    Unchanged,
    /// The command line program is not on the machine.
    MissingCLI,
    /// Something went wrong.
    Failed(String),
}

impl InstallResult {
    /// The message shown for the result.
    pub fn message(&self) -> String {
        match self {
            InstallResult::Installed(path) => {
                format!("The scheduled scan is on. Its file is at {}.", path.display())
            }
            InstallResult::Removed => "The scheduled scan is off.".to_string(),
            InstallResult::Unchanged => "The scheduled scan is already on.".to_string(),
            InstallResult::MissingCLI => {
                "The command line program is not on this Mac, so there is nothing to schedule."
                    .to_string()
            }
            InstallResult::Failed(reason) => format!("The scheduled scan could not be set up: {reason}"),
        }
    }
}

/// Writes the agent and asks launchd to load it.
pub fn install(settings: &ScheduleSettings, home: &Path) -> InstallResult {
    let Some(cli) = find_cli() else {
        return InstallResult::MissingCLI;
    };

    if settings.paths.is_empty() {
        return InstallResult::Failed("no folder was picked to scan".to_string());
    }

    let path = agent_path(home);
    if let Some(parent) = path.parent() {
        if let Err(error) = std::fs::create_dir_all(parent) {
            return InstallResult::Failed(error.to_string());
        }
    }

    let plist = agent_plist(settings, &cli, home);
    if let Err(error) = std::fs::write(&path, plist) {
        return InstallResult::Failed(error.to_string());
    }

    // The output of the scan is written to a file of its own, so that
    // the log is not lost when the log folder does not exist.
    for path in [log_path(home), report_path(home)] {
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
    }

    // The agent is unloaded first, so that a change of the schedule
    // takes effect instead of being ignored because the old one is
    // still loaded.
    let _ = unload(&path);
    match load(&path) {
        Ok(()) => InstallResult::Installed(path),
        Err(error) => InstallResult::Failed(error),
    }
}

/// Asks launchd to load the agent.
fn load(path: &Path) -> Result<(), String> {
    let output = std::process::Command::new("/bin/launchctl")
        .args(["load", "-w", &path.to_string_lossy()])
        .output()
        .map_err(|error| error.to_string())?;

    if output.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&output.stderr).trim().to_string())
    }
}

/// Asks launchd to unload the agent.
fn unload(path: &Path) -> Result<(), String> {
    let output = std::process::Command::new("/bin/launchctl")
        .args(["unload", "-w", &path.to_string_lossy()])
        .output()
        .map_err(|error| error.to_string())?;

    if output.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&output.stderr).trim().to_string())
    }
}

/// Removes the agent and asks launchd to unload it.
pub fn remove(home: &Path) -> InstallResult {
    let path = agent_path(home);

    if !path.exists() {
        return InstallResult::Unchanged;
    }

    let _ = unload(&path);

    match std::fs::remove_file(&path) {
        Ok(()) => InstallResult::Removed,
        Err(error) => InstallResult::Failed(error.to_string()),
    }
}

/// Whether the agent is loaded.
pub fn is_installed(home: &Path) -> bool {
    agent_path(home).exists()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_home(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-schedule-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn settings() -> ScheduleSettings {
        ScheduleSettings {
            paths: vec!["/Users/me/Pictures".to_string()],
            schedule: Schedule::Daily(3),
            hour: 3,
            weekday: 0,
            enabled: true,
        }
    }

    #[test]
    fn the_agent_file_says_what_it_should() {
        let home = temp_home("plist");
        let plist = agent_plist(
            &settings(),
            Path::new("/usr/local/bin/sift"),
            &home,
        );

        assert!(plist.contains(AGENT_LABEL));
        assert!(plist.contains("/usr/local/bin/sift"));
        assert!(plist.contains("/Users/me/Pictures"));
        assert!(plist.contains("StartCalendarInterval"));
        assert!(plist.contains("RunAtLoad"));
    }

    #[test]
    fn the_paths_in_the_agent_file_are_escaped() {
        let home = temp_home("escape");
        let mut settings = settings();
        settings.paths = vec!["/Users/me/A & B".to_string()];

        let plist = agent_plist(
            &settings,
            Path::new("/usr/local/bin/sift"),
            &home,
        );

        assert!(plist.contains("A &amp; B"));
        assert!(!plist.contains("A & B</string>"));
    }

    #[test]
    fn the_agent_file_is_where_launchd_looks_for_it() {
        let home = temp_home("path");
        let path = agent_path(&home);
        assert_eq!(
            path,
            home.join("Library")
                .join("LaunchAgents")
                .join(format!("{AGENT_LABEL}.plist"))
        );
    }

    #[test]
    fn the_schedule_says_how_often_it_runs() {
        assert_eq!(Schedule::Hourly.start_interval(), "3600");
        assert_eq!(Schedule::Daily(3).start_interval(), "86400");
        assert_eq!(Schedule::Weekly(1).start_interval(), "604800");
        assert_eq!(Schedule::Daily(3).hour(), Some(3));
    }

    #[test]
    fn an_agent_that_is_not_there_is_not_installed() {
        let home = temp_home("missing");
        assert!(!is_installed(&home));
    }

    /// The hourly agent repeats by the clock, not by the calendar.
    #[test]
    fn the_hourly_agent_repeats_by_the_clock() {
        let home = temp_home("hourly");
        let mut settings = settings();
        settings.schedule = Schedule::Hourly;

        let plist = agent_plist(
            &settings,
            Path::new("/usr/local/bin/sift"),
            &home,
        );

        assert!(plist.contains("StartInterval"));
        assert!(plist.contains("3600"));
        assert!(!plist.contains("StartCalendarInterval"));
    }

    /// The weekly agent waits for the right day of the week.
    #[test]
    fn the_weekly_agent_waits_for_its_day() {
        let home = temp_home("weekly");
        let mut settings = settings();
        settings.schedule = Schedule::Weekly(2);
        settings.weekday = 2;

        let plist = agent_plist(
            &settings,
            Path::new("/usr/local/bin/sift"),
            &home,
        );

        assert!(plist.contains("<key>Weekday</key>"));
        assert!(plist.contains("<integer>2</integer>"));
    }
}
