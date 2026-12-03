//! Volume identity.
//!
//! A volume has to be identified by something that survives a remount and
//! that cannot be spoofed by a disk that happens to be mounted under the
//! same name. The volume UUID is that thing. The device id is the
//! fallback, and when neither can be read the volume is *not* trusted:
//! a cleanup authorisation is never reused across a remount.

use std::ffi::CString;
use std::os::unix::ffi::OsStrExt;
use std::path::Path;

use serde::{Deserialize, Serialize};

/// `struct attrlist` from `<sys/attr.h>`, which libc does not define.
#[repr(C)]
#[derive(Clone, Copy)]
struct AttrList {
    bitmapcount: u16,
    reserved: u16,
    commonattr: u32,
    volattr: u32,
    dirattr: u32,
    fileattr: u32,
    forkattr: u32,
}

const ATTR_BIT_MAP_COUNT: u16 = 5;
/// The volume's UUID attribute.
///
/// The SDK's `ATTR_VOL_UUID` is `0x0004_0000`. The constant that was
/// used before was `0x8000_0000`, which asks for the encoded form and
/// answers with a length of four and nothing else, so every volume had
/// the same all-zero UUID.
const ATTR_VOL_UUID: u32 = 0x0004_0000;

/// The identity of a mounted volume.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VolumeIdentity {
    /// The volume UUID, when the filesystem records one.
    ///
    /// This is the primary identity. It is stable across remounts and
    /// different for two disks that are both called `Backup`.
    pub uuid: Option<String>,
    /// The device id of the volume, as a fallback identity.
    pub device: u64,
    /// The mount point.
    pub mount: String,
    /// The filesystem type, `apfs`, `hfs`, `msdos`, `exfat`, ...
    pub fs_type: String,
    /// Whether the volume is currently mounted read-only.
    pub read_only: bool,
    /// Total capacity in bytes.
    pub capacity: Option<u64>,
    /// Free space in bytes.
    pub free_space: Option<u64>,
}

impl VolumeIdentity {
    /// A short label for the volume, for display.
    pub fn label(&self) -> String {
        std::path::Path::new(&self.mount)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| self.mount.clone())
    }
}

/// Reads the identity of the volume a path lives on.
pub fn identity_of(path: &Path) -> Option<VolumeIdentity> {
    let c_path = CString::new(path.as_os_str().as_bytes()).ok()?;

    let mut stat: libc::statfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statfs(c_path.as_ptr(), &mut stat) } != 0 {
        return None;
    }

    let fs_type = unsafe {
        std::ffi::CStr::from_ptr(stat.f_fstypename.as_ptr())
            .to_string_lossy()
            .trim_end_matches('\0')
            .to_string()
    };

    // Whether the volume can be written to. The mount flag alone is not
    // enough: the root of an APFS system has the read-only bit set even
    // though it can be written to, because the system volume is sealed.
    // The question is answered by asking the filesystem.
    let read_only = is_read_only(path, stat.f_flags);

    let capacity = if stat.f_blocks > 0 {
        Some(stat.f_blocks as u64 * stat.f_bsize as u64)
    } else {
        None
    };
    let free_space = if stat.f_bavail > 0 {
        Some(stat.f_bavail as u64 * stat.f_bsize as u64)
    } else {
        None
    };

    // The device id of the mount point is the fallback identity. It is
    // stable for as long as the disk is the same disk.
    let device = std::fs::metadata(path)
        .map(|meta| std::os::unix::fs::MetadataExt::dev(&meta))
        .unwrap_or(0);

    Some(VolumeIdentity {
        uuid: volume_uuid(path),
        device,
        mount: path.to_string_lossy().into_owned(),
        fs_type,
        read_only,
        capacity,
        free_space,
    })
}

/// Whether a volume is mounted read-only.
///
/// The mount flag is the first word, but the root of an APFS system has
/// it set even though the system can be written to, because the system
/// volume is sealed. The question is therefore asked again of the data
/// volume that holds the files.
fn is_read_only(path: &Path, flags: u32) -> bool {
    if flags & libc::MNT_RDONLY as u32 == 0 {
        return false;
    }

    // The sealed root is not read-only in the sense that matters here:
    // the files live on the data volume, which is writable.
    if path == Path::new("/") {
        let data = Path::new("/System/Volumes/Data");
        // The path is a fixed one and holds no NUL, but a path that
        // cannot be made into a C string is not a path that can be
        // asked about, and the question is answered with the safe
        // answer instead of a panic.
        if let Ok(raw) = CString::new(data.as_os_str().as_encoded_bytes()) {
            let mut stat: libc::statfs = unsafe { std::mem::zeroed() };
            if unsafe { libc::statfs(raw.as_ptr(), &mut stat) } == 0 {
                return stat.f_flags & libc::MNT_RDONLY as u32 != 0;
            }
        }
    }

    true
}

/// Reads the volume UUID of the filesystem a path lives on.
pub fn volume_uuid(path: &Path) -> Option<String> {
    let c_path = CString::new(path.as_os_str().as_bytes()).ok()?;

    let mut list = AttrList {
        bitmapcount: ATTR_BIT_MAP_COUNT,
        reserved: 0,
        commonattr: 0,
        volattr: ATTR_VOL_UUID,
        dirattr: 0,
        fileattr: 0,
        forkattr: 0,
    };

    let mut buffer = [0u8; 64];

    let result = unsafe {
        libc::getattrlist(
            c_path.as_ptr(),
            &mut list as *mut AttrList as *mut libc::c_void,
            buffer.as_mut_ptr() as *mut libc::c_void,
            buffer.len(),
            libc::FSOPT_NOFOLLOW,
        )
    };

    if result < 0 {
        return None;
    }

    // The reply begins with the length of the fixed part, and the UUID
    // follows it.
    if buffer.len() < 20 {
        return None;
    }
    let uuid: [u8; 16] = buffer[4..20].try_into().ok()?;
    Some(format_uuid(&uuid))
}

/// Formats a raw UUID the way Apple does: upper case, hyphenated.
fn format_uuid(bytes: &[u8; 16]) -> String {
    let hex: Vec<String> = bytes.iter().map(|b| format!("{b:02X}")).collect();
    format!(
        "{}-{}-{}-{}-{}",
        hex[0..4].join(""),
        hex[4..6].join(""),
        hex[6..8].join(""),
        hex[8..10].join(""),
        hex[10..16].join("")
    )
}

/// Whether a path is on a volume Sift may clean.
///
/// A cleanup authorisation names a volume UUID. If the UUID cannot be
/// read now, the authorisation cannot be checked, and the answer is no.
pub fn matches_authorisation(
    path: &Path,
    authorised_uuid: Option<&str>,
    authorised_device: u64,
) -> bool {
    let Some(current) = identity_of(path) else {
        return false;
    };
    match authorised_uuid {
        Some(authorised) => current.uuid.as_deref() == Some(authorised),
        None => current.device == authorised_device,
    }
}

/// A volume as the app shows it.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct VolumeInfo {
    /// The index of the volume, which the app uses to name it.
    pub index: u32,
    /// The name of the volume.
    pub name: String,
    /// The mount point.
    pub mount: String,
    /// The volume UUID.
    pub uuid: Option<String>,
    /// The filesystem type.
    pub fs_type: String,
    /// Whether the volume is internal to this Mac.
    pub internal: bool,
    /// Whether the volume is removable.
    pub removable: bool,
    /// Whether the volume is local.
    pub local: bool,
    /// Whether the volume is read-only.
    pub read_only: bool,
    /// The total capacity in bytes.
    pub capacity: Option<u64>,
    /// The free space in bytes.
    pub free_space: Option<u64>,
}

/// Lists the mounted volumes.
///
/// The list comes from the system's mount table, so a disk that was
/// mounted under a name the app does not know is still listed. Nothing
/// in a volume is read: only the mount point's own metadata is asked
/// for.
pub fn list_volumes() -> Vec<VolumeInfo> {
    let mut mounts: Vec<(String, bool)> = vec![("/".to_string(), true)];

    if let Ok(entries) = std::fs::read_dir("/Volumes") {
        for entry in entries.flatten() {
            let path = entry.path();
            // A directory under /Volumes that is not a mount point is
            // not a volume.
            if !path.is_dir() {
                continue;
            }
            mounts.push((path.to_string_lossy().into_owned(), false));
        }
    }

    mounts.sort();
    mounts.dedup();

    let mut out = Vec::new();
    for (mount, internal) in mounts {
        let path = Path::new(&mount);
        let Some(identity) = identity_of(path) else {
            continue;
        };
        // A directory under /Volumes that is not a mount point reports the
        // identity of the volume that holds it. Those are skipped.
        if !internal && !is_mount_point(path) {
            continue;
        }

        let name = Path::new(&mount)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| mount.clone());

        out.push(VolumeInfo {
            index: out.len() as u32,
            name,
            mount,
            uuid: identity.uuid,
            fs_type: identity.fs_type,
            internal,
            removable: !internal,
            local: true,
            read_only: identity.read_only,
            capacity: identity.capacity,
            free_space: identity.free_space,
        });
    }

    out
}

/// Whether a path is the mount point of a volume.
///
/// The device id of the path is compared with the device id of its
/// parent: a mount point is where the device changes.
fn is_mount_point(path: &Path) -> bool {
    let Some(identity) = identity_of(path) else {
        return false;
    };
    let Some(parent) = path.parent() else {
        return true;
    };
    match identity_of(parent) {
        Some(parent) => parent.device != identity.device,
        None => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_root_volume_has_an_identity() {
        let id = identity_of(Path::new("/")).expect("the root volume exists");
        assert!(!id.fs_type.is_empty());
        assert!(id.capacity.unwrap_or(0) > 0);
    }

    #[test]
    fn the_root_volume_has_a_uuid() {
        let uuid = volume_uuid(Path::new("/"));
        assert!(uuid.is_some(), "APFS reports a volume UUID");
        assert_eq!(uuid.unwrap().len(), 36);
    }

    #[test]
    fn a_missing_path_has_no_identity() {
        assert!(identity_of(Path::new("/definitely/not/here/xyz")).is_none());
    }

    #[test]
    fn authorisation_needs_a_matching_uuid() {
        let uuid = volume_uuid(Path::new("/")).unwrap();
        assert!(matches_authorisation(Path::new("/"), Some(&uuid), 0));
        assert!(!matches_authorisation(Path::new("/"), Some("nope"), 0));
    }

    #[test]
    fn authorisation_falls_back_to_the_device() {
        let id = identity_of(Path::new("/")).unwrap();
        assert!(matches_authorisation(Path::new("/"), None, id.device));
        assert!(!matches_authorisation(
            Path::new("/"),
            None,
            id.device.wrapping_add(1)
        ));
    }

    #[test]
    fn the_mounted_volumes_are_listed() {
        let volumes = list_volumes();
        assert!(!volumes.is_empty());
        assert!(volumes.iter().any(|v| v.mount == "/"));
    }
}
