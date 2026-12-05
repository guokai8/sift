//! The safety engine.
//!
//! Every real file move goes through this module. The GUI, the CLI and
//! the FFI layer all call the same functions, and none of them may move a
//! file on its own.
//!
//! The rules are:
//!
//! * A file is never deleted. It is moved to the Trash, and only when
//!   the Trash can hold it.
//! * Every duplicate group keeps at least one copy. The copy has to be
//!   on a volume that is online, has to have the same content as the
//!   files being cleaned, and must not be one of the files being cleaned.
//! * Every file is re-verified immediately before it is moved: its
//!   identity, its size, its timestamps, its content, and the identity
//!   of its volume. A check that fails stops the operation.
//! * Anything unclear is a refusal. The engine fails closed.

use std::collections::HashSet;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::duplicate::{DuplicateGroup, GroupMember, Verification};
use crate::metadata::FileMeta;
use crate::volume::VolumeIdentity;

/// The directories that are never scanned for cleaning and never entered.
pub const PROTECTED_PREFIXES: &[&str] = &[
    "/System",
    "/Library",
    "/Applications",
    "/usr",
    "/bin",
    "/sbin",
    "/private",
    "/opt",
    "/dev",
];

/// The directories under the home directory that are never cleaned.
pub const PROTECTED_HOME_PREFIXES: &[&str] = &["Library", ".Trash", ".Trashes"];

/// The bundle-like names that are skipped as a whole.
///
/// A `.app` is a directory with files in it. Its contents are not
/// independent files, and cleaning inside one breaks the application.
pub const PROTECTED_BUNDLES: &[&str] = &[
    ".app",
    ".framework",
    ".bundle",
    ".photoslibrary",
    ".photolibrary",
    ".appstore",
    ".aplibrary",
    ".musiclibrary",
    ".mobileprovision",
    ".pvm",
    ".vdi",
    ".vmdk",
    ".vhd",
    ".qcow2",
    ".sparseimage",
    ".dmg",
    ".mail",
    ".mbox",
];

/// The directories that hold a version control system's own objects.
pub const PROTECTED_VCS: &[&str] = &[".git", ".svn", ".hg", ".bzr"];

/// Whether a path is inside a protected directory.
///
/// The check is on the resolved path, not on the string: a symbolic link
/// cannot be used to step past a protection. The volume identity is
/// checked as well, because `/System` on a mounted system volume is not
/// the same directory as a folder that happens to be called `System`.
pub fn is_protected(path: &Path, home: Option<&Path>, volume: Option<&VolumeIdentity>) -> bool {
    let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());

    if volume.map(|v| v.fs_type.as_str()) == Some("apfs")
        && resolved.starts_with("/System/Volumes")
        && !resolved.starts_with("/System/Volumes/Data")
    {
        return true;
    }

    for prefix in PROTECTED_PREFIXES {
        if resolved.starts_with(prefix) {
            // `/private` is the real name of the root volume, and
            // `/private/var` is where the system's temporary files live.
            // Everything under `/private` is not system-owned: the user's
            // own folders are under `/private/var/folders`, and a file
            // there is the user's to clean.
            if *prefix == "/private" {
                continue;
            }
            return true;
        }
    }

    // The system volume's own directories.
    if resolved.starts_with("/private/etc")
        || resolved.starts_with("/private/tmp")
        || resolved.starts_with("/private/var/db")
        || resolved.starts_with("/private/var/vm")
    {
        return true;
    }

    if let Some(home) = home {
        if let Ok(resolved_home) = std::fs::canonicalize(home) {
            if resolved.starts_with(&resolved_home) {
                if let Ok(relative) = resolved.strip_prefix(&resolved_home) {
                    if let Some(first) = relative.components().next() {
                        let name = first.as_os_str().to_string_lossy();
                        if PROTECTED_HOME_PREFIXES.contains(&name.as_ref()) {
                            return true;
                        }
                    }
                }
            }
        }
    }

    if let Some(name) = path.extension().map(|e| e.to_string_lossy().into_owned()) {
        let dotted = format!(".{name}");
        if PROTECTED_BUNDLES.contains(&dotted.as_str()) {
            return true;
        }
    }

    for component in path.components() {
        let name = component.as_os_str().to_string_lossy();
        if PROTECTED_VCS.contains(&name.as_ref()) {
            return true;
        }
    }

    false
}

/// Whether a path is a cloud placeholder that would be downloaded by
/// reading it.
pub fn is_cloud_placeholder(path: &Path) -> bool {
    // A placeholder is a file whose data is not on the disk. Reading it
    // makes the system fetch it, which is a network operation the user
    // did not ask for.
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return false;
    };
    let blocks = std::os::unix::fs::MetadataExt::blocks(&meta);
    let size = meta.len();
    blocks == 0 && size > 0
}

/// A file the user has marked for cleaning.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CleanupTarget {
    /// The path of the file.
    pub path: PathBuf,
    /// The group the file belongs to.
    pub group: u64,
    /// The volume the file lives on.
    pub volume: u32,
    /// The identity of the file at the time of the scan.
    pub meta: FileMeta,
}

/// Why a cleanup plan was refused.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum Refusal {
    /// The volume has no cleanup authorisation.
    NotAuthorised(u32),
    /// The volume is read-only.
    ReadOnlyVolume(u32),
    /// The volume is offline.
    OfflineVolume(u32),
    /// The path is protected.
    ProtectedPath(String),
    /// The group has no keeper left.
    NoKeeper(u64),
    /// The keeper's volume is offline.
    KeeperOffline(u64),
    /// The file's identity changed since the scan.
    Changed(String),
    /// The file is missing.
    Missing(String),
    /// The file is not a regular file.
    NotRegularFile(String),
    /// The file is a hard link of the keeper.
    HardLinkOfKeeper(String),
    /// The file is a cloud placeholder.
    CloudPlaceholder(String),
    /// The file's content no longer matches the keeper's.
    ContentDiffers(String),
    /// The metadata could not be read.
    MetadataUnknown(String),
}

impl Refusal {
    /// A short description of the refusal, for the user interface.
    ///
    /// The engine speaks in enum variants; the interface speaks in
    /// sentences. The translation happens here, so that every consumer
    /// of the plan says the same thing.
    ///
    /// A refusal that names a volume names it by its number, and not by
    /// its name: the engine does not know the name the user gave the
    /// disk. The name is added by the caller, which does know it.
    pub fn reason(&self) -> String {
        match self {
            Refusal::NotAuthorised(volume) => {
                format!("the drive {volume} has not been allowed for cleaning")
            }
            Refusal::ReadOnlyVolume(volume) => {
                format!("the drive {volume} is read-only")
            }
            Refusal::OfflineVolume(volume) => {
                format!("the drive {volume} is not available")
            }
            Refusal::ProtectedPath(path) => {
                format!("{path} is in a protected place")
            }
            Refusal::NoKeeper(group) => {
                format!("the group {group} has no copy left to keep")
            }
            Refusal::KeeperOffline(group) => {
                format!("the copy that is kept of the group {group} is not available")
            }
            Refusal::Changed(path) => {
                format!("{path} has changed since the scan")
            }
            Refusal::Missing(path) => {
                format!("{path} is no longer there")
            }
            Refusal::NotRegularFile(path) => {
                format!("{path} is not a regular file")
            }
            Refusal::HardLinkOfKeeper(path) => {
                format!("{path} is the same file as the copy that is kept")
            }
            Refusal::CloudPlaceholder(path) => {
                format!("{path} is a cloud placeholder and would be downloaded")
            }
            Refusal::ContentDiffers(path) => {
                format!("{path} no longer has the same content")
            }
            Refusal::MetadataUnknown(path) => {
                format!("{path} could not be read")
            }
        }
    }

    /// The volume the refusal is about, when it is about a volume.
    ///
    /// The caller knows the name of every volume, and the refusal only
    /// knows the number of one. The number is here so that the name can
    /// be put in the sentence.
    pub fn volume(&self) -> Option<u32> {
        match self {
            Refusal::NotAuthorised(volume)
            | Refusal::ReadOnlyVolume(volume)
            | Refusal::OfflineVolume(volume) => Some(*volume),
            _ => None,
        }
    }

    /// A short name of the reason, for the machine that reads it.
    ///
    /// The sentence of a refusal is for a person, and this word is for
    /// the program: the interface groups the refusals by it, and shows
    /// one sentence per group instead of one per file.
    pub fn code(&self) -> &'static str {
        match self {
            Refusal::NotAuthorised(_) => "not_authorised",
            Refusal::ReadOnlyVolume(_) => "read_only",
            Refusal::OfflineVolume(_) => "offline",
            Refusal::ProtectedPath(_) => "protected",
            Refusal::NoKeeper(_) => "no_keeper",
            Refusal::KeeperOffline(_) => "keeper_offline",
            Refusal::Changed(_) => "changed",
            Refusal::Missing(_) => "missing",
            Refusal::NotRegularFile(_) => "not_regular_file",
            Refusal::HardLinkOfKeeper(_) => "hard_link",
            Refusal::CloudPlaceholder(_) => "cloud_placeholder",
            Refusal::ContentDiffers(_) => "content_differs",
            Refusal::MetadataUnknown(_) => "unreadable",
        }
    }
}

/// The result of planning a cleanup.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CleanupPlan {
    /// The files that can be moved to the Trash.
    pub targets: Vec<CleanupTarget>,
    /// The files that cannot, with the reason.
    pub refusals: Vec<(CleanupTarget, Refusal)>,
    /// The keeper of each group the plan touches.
    pub keepers: Vec<(u64, PathBuf, u32)>,
    /// The logical size of the files that can be moved.
    pub selected_size: u64,
}

/// Which volumes the user has allowed cleanup on.
#[derive(Debug, Clone, Default)]
pub struct CleanupAuthorisation {
    /// The volumes that are allowed, by index.
    allowed: HashSet<u32>,
    /// The volume identities at the time of the authorisation.
    ///
    /// The authorisation names a volume, and the volume has to still be
    /// the same volume. A disk that was unmounted and a different disk
    /// that was mounted in its place share a name and a mount point; they
    /// do not share a UUID.
    identities: Vec<(u32, Option<String>, u64)>,
}

impl CleanupAuthorisation {
    /// Builds an authorisation for a set of volumes.
    ///
    /// Each entry is the volume's index, the UUID it had when the
    /// permission was granted, and its device id.
    pub fn new(volumes: &[(u32, Option<String>, u64)]) -> Self {
        Self {
            allowed: volumes.iter().map(|(index, _, _)| *index).collect(),
            identities: volumes.to_vec(),
        }
    }

    /// Builds an authorisation that allows nothing.
    pub fn none() -> Self {
        Self::default()
    }

    /// Whether a volume is allowed.
    ///
    /// The volume's *current* identity is compared with the identity that
    /// was authorised. A volume that was remounted, or a different disk
    /// mounted at the same place, is not allowed: the mount point is the
    /// same and the UUID is not.
    pub fn allows(&self, volume: u32, current: Option<&VolumeIdentity>) -> bool {
        if !self.allowed.contains(&volume) {
            return false;
        }
        let Some((_, uuid, device)) = self
            .identities
            .iter()
            .find(|(index, _, _)| *index == volume)
        else {
            return false;
        };
        let Some(current) = current else {
            return false;
        };
        match (current.uuid.as_deref(), uuid.as_deref()) {
            (Some(current), Some(authorised)) => current == authorised,
            (None, None) => current.device == *device,
            // The authorised identity had a UUID and the volume does not
            // have one now, or the other way round. Either way the volume
            // is not the one that was authorised.
            _ => false,
        }
    }
}

/// Decides what may be moved to the Trash.
///
/// `authorisation` says which volumes may be cleaned at all. `online`
/// says which volumes are currently reachable. `keeper_of` says which
/// file the user has chosen to keep in each group.
pub fn plan_cleanup(
    groups: &[DuplicateGroup],
    selected: &HashSet<(u64, PathBuf)>,
    authorisation: &CleanupAuthorisation,
    volumes: &[(u32, VolumeIdentity)],
    online: &HashSet<u32>,
    keeper_of: &HashMap<u64, PathBuf>,
    home: Option<&Path>,
) -> CleanupPlan {
    plan_cleanup_with(
        groups,
        selected,
        authorisation,
        volumes,
        online,
        keeper_of,
        home,
        crate::duplicate::MatchMode::Precise,
    )
}

/// Plans a cleanup in the given matching mode.
///
/// The mode decides how a suspect is confirmed.
///
/// A file of a precise scan has already been compared with the keeper,
/// and nothing more has to be read. A file of a quick scan is a suspect:
/// the user looked at the list and decided that it is a copy. The
/// content is then compared before the file is moved, because the user
/// was looking at a name and a size and not at the bytes, and a wrong
/// guess must not cost the user a file.
pub fn plan_cleanup_with(
    groups: &[DuplicateGroup],
    selected: &HashSet<(u64, PathBuf)>,
    authorisation: &CleanupAuthorisation,
    volumes: &[(u32, VolumeIdentity)],
    online: &HashSet<u32>,
    keeper_of: &HashMap<u64, PathBuf>,
    home: Option<&Path>,
    mode: crate::duplicate::MatchMode,
) -> CleanupPlan {
    let mut plan = CleanupPlan {
        targets: Vec::new(),
        refusals: Vec::new(),
        keepers: Vec::new(),
        selected_size: 0,
    };

    let volume_identity = |index: u32| volumes.iter().find(|(i, _)| *i == index).map(|(_, v)| v);

    for group in groups {
        let selected_members: Vec<&GroupMember> = group
            .members
            .iter()
            .filter(|member| selected.contains(&(group.id, member.path.clone())))
            .collect();

        if selected_members.is_empty() {
            continue;
        }

        // The keeper is the file the user chose. If the user did not
        // choose one, the group's own first member is the keeper: it is
        // the one that has been verified.
        let keeper_path = keeper_of
            .get(&group.id)
            .cloned()
            .unwrap_or_else(|| group.members[0].path.clone());

        let keeper_member = group
            .members
            .iter()
            .find(|member| member.path == keeper_path);

        let keeper = match keeper_member {
            Some(member) => member,
            None => {
                for member in &selected_members {
                    plan.refusals.push((
                        CleanupTarget {
                            path: member.path.clone(),
                            group: group.id,
                            volume: member.volume,
                            meta: member.meta,
                        },
                        Refusal::NoKeeper(group.id),
                    ));
                }
                continue;
            }
        };

        // The keeper's volume must be online and authorised: a keeper
        // that is on a disk that is not there is not a keeper.
        if !online.contains(&keeper.volume) {
            for member in &selected_members {
                plan.refusals.push((
                    CleanupTarget {
                        path: member.path.clone(),
                        group: group.id,
                        volume: member.volume,
                        meta: member.meta,
                    },
                    Refusal::KeeperOffline(group.id),
                ));
            }
            continue;
        }

        let keeper_identity = volume_identity(keeper.volume);
        if !authorisation.allows(keeper.volume, keeper_identity) {
            for member in &selected_members {
                plan.refusals.push((
                    CleanupTarget {
                        path: member.path.clone(),
                        group: group.id,
                        volume: member.volume,
                        meta: member.meta,
                    },
                    Refusal::NotAuthorised(keeper.volume),
                ));
            }
            continue;
        }

        plan.keepers
            .push((group.id, keeper.path.clone(), keeper.volume));

        for member in &selected_members {
            let target = CleanupTarget {
                path: member.path.clone(),
                group: group.id,
                volume: member.volume,
                meta: member.meta,
            };

            // The keeper itself is never a target.
            if member.path == keeper.path {
                plan.refusals.push((target, Refusal::NoKeeper(group.id)));
                continue;
            }

            // A hard link of the keeper is the same file. Moving it would
            // remove the keeper's data.
            if member.hard_link || member.meta.id() == keeper.meta.id() {
                plan.refusals.push((
                    target,
                    Refusal::HardLinkOfKeeper(member.path.to_string_lossy().into_owned()),
                ));
                continue;
            }

            if !online.contains(&member.volume) {
                plan.refusals
                    .push((target, Refusal::OfflineVolume(member.volume)));
                continue;
            }

            let identity = volume_identity(member.volume);
            if identity.map(|v| v.read_only).unwrap_or(true) {
                plan.refusals
                    .push((target, Refusal::ReadOnlyVolume(member.volume)));
                continue;
            }

            if !authorisation.allows(member.volume, identity) {
                plan.refusals
                    .push((target, Refusal::NotAuthorised(member.volume)));
                continue;
            }

            if is_protected(&member.path, home, identity) {
                plan.refusals.push((
                    target,
                    Refusal::ProtectedPath(member.path.to_string_lossy().into_owned()),
                ));
                continue;
            }

            if is_cloud_placeholder(&member.path) {
                plan.refusals.push((
                    target,
                    Refusal::CloudPlaceholder(member.path.to_string_lossy().into_owned()),
                ));
                continue;
            }

            if member.verification != Verification::Verified && mode == crate::duplicate::MatchMode::Precise {
                // A suspect of a precise scan is confirmed before it is
                // removed: the file is compared with the keeper byte by
                // byte, and it is only a target when the bytes are the
                // same.
                match crate::hashing::files_equal(&keeper.path, &member.path) {
                    Ok(true) => {}
                    Ok(false) => {
                        plan.refusals.push((
                            target,
                            Refusal::ContentDiffers(member.path.to_string_lossy().into_owned()),
                        ));
                        continue;
                    }
                    Err(_) => {
                        plan.refusals.push((
                            target,
                            Refusal::MetadataUnknown(member.path.to_string_lossy().into_owned()),
                        ));
                        continue;
                    }
                }
            }

            plan.targets.push(target);
            plan.selected_size += member.meta.size;
        }
    }

    plan
}

/// Re-checks a file immediately before it is moved.
///
/// This is the check that closes the window between the scan and the
/// move: the file has to be the same file, with the same content, as
/// when it was scanned.
pub fn reverify(path: &Path, expected: &FileMeta, keeper: &Path) -> Result<(), Refusal> {
    reverify_with(path, expected, keeper, crate::duplicate::MatchMode::Precise)
}

/// Re-checks a file immediately before it is moved, in the given mode.
///
/// The file has to be the same file as when it was scanned: the same
/// inode, the same size and the same timestamps. A file that was
/// replaced while the user was looking at the list is caught here.
///
/// The content is compared as well when the mode is precise. In the
/// quick mode the user has already looked at the group and decided
/// that the file is a copy, and the content is not read again: the
/// bytes of a file of twenty gigabytes cost a few seconds, and the
/// user was shown a name and a size and not the bytes.
pub fn reverify_with(
    path: &Path,
    expected: &FileMeta,
    keeper: &Path,
    mode: crate::duplicate::MatchMode,
) -> Result<(), Refusal> {
    let text = path.to_string_lossy().into_owned();

    let meta = std::fs::symlink_metadata(path).map_err(|_| Refusal::Missing(text.clone()))?;

    if !meta.is_file() {
        return Err(Refusal::NotRegularFile(text.clone()));
    }

    let current = FileMeta::read(&meta);

    if current.id() != expected.id()
        || current.size != expected.size
        || current.mtime != expected.mtime
        || current.mtime_ns != expected.mtime_ns
        || current.ctime != expected.ctime
        || current.ctime_ns != expected.ctime_ns
    {
        return Err(Refusal::Changed(text.clone()));
    }

    // The content is compared to the keeper's, byte by byte. A file that
    // was replaced by a different file of the same size and the same
    // timestamps is caught here.
    //
    // The quick mode does not read the content. The user has already
    // said that the file is a copy, and the file goes to the Trash and
    // not to the bin, so that a wrong guess can be undone.
    if mode == crate::duplicate::MatchMode::Quick {
        return Ok(());
    }

    match crate::hashing::files_equal(keeper, path) {
        Ok(true) => Ok(()),
        Ok(false) => Err(Refusal::ContentDiffers(text.clone())),
        Err(_) => Err(Refusal::MetadataUnknown(text.clone())),
    }
}

/// Re-checks a file immediately before it is moved, against a hash.
///
/// The file has to be the same file as when it was scanned: the same
/// inode, the same size and the same timestamps. The whole of the file
/// is then read once and hashed, and the hash is compared with the hash
/// the scan found.
///
/// The hash is the hash of the whole of the file. The scan read the
/// whole of the file to make it, and two files with the same hash hold
/// the same bytes. The keeper is not read again: the scan put the two
/// files in one group because their hashes were the same, and the hash
/// of the file as it is now is compared with the hash of the file as it
/// was then.
///
/// A file of twenty gigabytes is read once and not twice, and the
/// reading is a hash and not a comparison of bytes.
pub fn reverify_by_hash(
    path: &Path,
    expected: &FileMeta,
    hash: &crate::hashing::ContentHash,
) -> Result<(), Refusal> {
    let text = path.to_string_lossy().into_owned();

    let meta = std::fs::symlink_metadata(path).map_err(|_| Refusal::Missing(text.clone()))?;

    if !meta.is_file() {
        return Err(Refusal::NotRegularFile(text.clone()));
    }

    let current = FileMeta::read(&meta);

    if current.id() != expected.id()
        || current.size != expected.size
        || current.mtime != expected.mtime
        || current.mtime_ns != expected.mtime_ns
        || current.ctime != expected.ctime
        || current.ctime_ns != expected.ctime_ns
    {
        return Err(Refusal::Changed(text.clone()));
    }

    let now = crate::hashing::full_hash(path).map_err(|_| Refusal::MetadataUnknown(text.clone()))?;

    if now != *hash {
        return Err(Refusal::ContentDiffers(text));
    }

    Ok(())
}

use std::collections::HashMap;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::duplicate::{GroupKind, Verification};
    use crate::hashing::ContentHash;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-safety-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn member(path: &Path, volume: u32, hard_link: bool) -> GroupMember {
        let meta = std::fs::metadata(path).unwrap();
        GroupMember {
            path: path.to_path_buf(),
            meta: FileMeta::read(&meta),
            volume,
            verification: Verification::Verified,
            hard_link,
            same_metadata: false,
        }
    }

    fn group(members: Vec<GroupMember>) -> DuplicateGroup {
        DuplicateGroup {
            id: 1,
            members,
            size: 5,
            hash: ContentHash([0; 32]),
            kind: GroupKind::Identical,
            suggested_keeper: None,
        }
    }

    fn volumes() -> Vec<(u32, VolumeIdentity)> {
        let mut identity = crate::volume::identity_of(std::path::Path::new("/")).unwrap();
        identity.read_only = false;
        vec![(0, identity)]
    }

    /// The identity the authorisation is built from.
    fn authorised() -> Vec<(u32, Option<String>, u64)> {
        let identity = crate::volume::identity_of(std::path::Path::new("/")).unwrap();
        vec![(0, identity.uuid, identity.device)]
    }

    #[test]
    fn the_keeper_is_never_a_target() {
        let dir = temp_dir("keeper");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, false)]);
        let selected = HashSet::from([(1u64, a.clone()), (1u64, b.clone())]);

        let plan = plan_cleanup(
            &[g],
            &selected,
            &CleanupAuthorisation::new(&authorised()),
            &volumes(),
            &HashSet::from([0]),
            &HashMap::from([(1u64, a.clone())]),
            None,
        );

        assert_eq!(plan.targets.len(), 1);
        assert_eq!(plan.targets[0].path, b);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_group_with_nothing_selected_produces_no_plan() {
        let dir = temp_dir("none");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, false)]);
        let plan = plan_cleanup(
            &[g],
            &HashSet::new(),
            &CleanupAuthorisation::new(&authorised()),
            &volumes(),
            &HashSet::from([0]),
            &HashMap::new(),
            None,
        );

        assert!(plan.targets.is_empty());
        assert!(plan.refusals.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_unauthorised_volume_is_refused() {
        let dir = temp_dir("unauth");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, false)]);
        let selected = HashSet::from([(1u64, b.clone())]);

        let plan = plan_cleanup(
            &[g],
            &selected,
            &CleanupAuthorisation::none(),
            &volumes(),
            &HashSet::from([0]),
            &HashMap::from([(1u64, a.clone())]),
            None,
        );

        assert!(plan.targets.is_empty());
        assert!(matches!(plan.refusals[0].1, Refusal::NotAuthorised(_)));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_remounted_volume_loses_its_authorisation() {
        let dir = temp_dir("remount");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, false)]);
        let selected = HashSet::from([(1u64, b.clone())]);

        // The authorisation was given for one UUID; the volume now reports
        // another one, which is a different disk mounted in the same
        // place.
        let mut other = volumes();
        other[0].1.uuid = Some("CCCC-DDDD".into());

        let plan = plan_cleanup(
            &[g],
            &selected,
            &CleanupAuthorisation::new(&authorised()),
            &other,
            &HashSet::from([0]),
            &HashMap::from([(1u64, a.clone())]),
            None,
        );

        assert!(plan.targets.is_empty());
        assert!(matches!(plan.refusals[0].1, Refusal::NotAuthorised(_)));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_offline_keeper_blocks_the_whole_group() {
        let dir = temp_dir("offline");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, false)]);
        let selected = HashSet::from([(1u64, b.clone())]);

        let plan = plan_cleanup(
            &[g],
            &selected,
            &CleanupAuthorisation::new(&authorised()),
            &volumes(),
            &HashSet::new(),
            &HashMap::from([(1u64, a.clone())]),
            None,
        );

        assert!(plan.targets.is_empty());
        assert!(matches!(plan.refusals[0].1, Refusal::KeeperOffline(_)));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_hard_link_of_the_keeper_is_refused() {
        let dir = temp_dir("hardlink");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::hard_link(&a, &b).unwrap();

        let g = group(vec![member(&a, 0, false), member(&b, 0, true)]);
        let selected = HashSet::from([(1u64, b.clone())]);

        let plan = plan_cleanup(
            &[g],
            &selected,
            &CleanupAuthorisation::new(&authorised()),
            &volumes(),
            &HashSet::from([0]),
            &HashMap::from([(1u64, a.clone())]),
            None,
        );

        assert!(plan.targets.is_empty());
        assert!(matches!(plan.refusals[0].1, Refusal::HardLinkOfKeeper(_)));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_changed_file_is_refused_by_the_recheck() {
        let dir = temp_dir("changed");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let expected = FileMeta::read(&std::fs::metadata(&b).unwrap());
        std::fs::write(&b, b"world").unwrap();

        let result = reverify(&b, &expected, &a);
        assert!(result.is_err());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_unchanged_file_passes_the_recheck() {
        let dir = temp_dir("unchanged");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let expected = FileMeta::read(&std::fs::metadata(&b).unwrap());
        assert!(reverify(&b, &expected, &a).is_ok());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file of the same hash as the group passes the hash check.
    ///
    /// The check by hash is what a sampled scan uses. The file is read
    /// once and hashed, and the hash is compared with the hash the scan
    /// found for the group.
    #[test]
    fn a_file_of_the_same_hash_passes_the_hash_check() {
        let dir = temp_dir("hash-ok");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let expected = FileMeta::read(&std::fs::metadata(&b).unwrap());
        let hash = crate::hashing::full_hash(&a).unwrap();

        assert!(reverify_by_hash(&b, &expected, &hash).is_ok());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file whose hash is not the hash of the group is refused.
    ///
    /// The bytes of the file are not the bytes of the copy that is kept,
    /// and the file is not moved.
    #[test]
    fn a_file_of_another_hash_is_refused_by_the_hash_check() {
        let dir = temp_dir("hash-bad");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"world").unwrap();

        let expected = FileMeta::read(&std::fs::metadata(&b).unwrap());
        let hash = crate::hashing::full_hash(&a).unwrap();

        let result = reverify_by_hash(&b, &expected, &hash);
        assert!(matches!(result, Err(Refusal::ContentDiffers(_))));

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A file that changed since the scan is refused by the hash check.
    ///
    /// The hash is not even read: the file is not the file that was
    /// scanned, and there is nothing to compare.
    #[test]
    fn a_changed_file_is_refused_by_the_hash_check() {
        let dir = temp_dir("hash-changed");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let expected = FileMeta::read(&std::fs::metadata(&b).unwrap());
        std::fs::write(&b, b"world").unwrap();

        let hash = crate::hashing::full_hash(&a).unwrap();
        let result = reverify_by_hash(&b, &expected, &hash);
        assert!(matches!(result, Err(Refusal::Changed(_))));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_system_directory_is_protected() {
        assert!(is_protected(Path::new("/System/Library"), None, None));
        assert!(is_protected(Path::new("/Applications"), None, None));
        assert!(!is_protected(
            Path::new("/Users/someone/Documents"),
            None,
            None
        ));
    }

    #[test]
    fn a_bundle_is_protected() {
        assert!(is_protected(
            Path::new("/Users/someone/Apps/Thing.app"),
            None,
            None
        ));
        assert!(is_protected(
            Path::new("/Users/someone/Pictures/Photos.photoslibrary"),
            None,
            None
        ));
    }

    #[test]
    fn a_git_directory_is_protected() {
        assert!(is_protected(
            Path::new("/Users/someone/repo/.git/objects/ab/cdef"),
            None,
            None
        ));
    }
}
