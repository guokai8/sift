//! File identity and metadata fingerprinting.
//!
//! A duplicate file is only ever decided on content. Identity is used for
//! two other things: telling hard links apart from independent copies, and
//! proving at cleanup time that the file on disk is still the file that was
//! scanned.

use std::fs::Metadata;
use std::os::unix::fs::MetadataExt;
use std::path::Path;

use serde::{Deserialize, Serialize};

/// The identity of a file on one volume.
///
/// `dev` and `ino` together identify an inode on a POSIX volume. Together
/// with the volume they identify it globally.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct FileId {
    /// The device the inode lives on.
    pub dev: u64,
    /// The inode number.
    pub ino: u64,
}

/// The metadata captured for every scanned file.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct FileMeta {
    /// Volume the file lives on.
    pub dev: u64,
    /// Inode number.
    pub ino: u64,
    /// Logical size in bytes.
    pub size: u64,
    /// Number of hard links.
    pub nlink: u64,
    /// Allocated blocks (512 byte units on macOS).
    pub blocks: u64,
    /// POSIX permission bits and file type.
    pub mode: u32,
    /// BSD file flags (`UF_HIDDEN`, `UF_IMMUTABLE`, ...).
    pub flags: u32,
    /// Owner uid.
    pub uid: u32,
    /// Owner gid.
    pub gid: u32,
    /// Modification time, seconds since the epoch.
    pub mtime: i64,
    /// Modification time, nanosecond part.
    pub mtime_ns: i64,
    /// Status change time, seconds since the epoch.
    pub ctime: i64,
    /// Status change time, nanosecond part.
    pub ctime_ns: i64,
    /// Creation time, when the filesystem records one.
    pub birthtime: Option<i64>,
}

impl FileMeta {
    /// Reads the metadata of a file.
    #[allow(unused_assignments)]
    pub fn read(meta: &Metadata) -> Self {
        let mut flags = 0u32;
        let mut birthtime = None;
        #[cfg(target_os = "macos")]
        {
            use std::os::macos::fs::MetadataExt;
            flags = meta.st_flags();
            birthtime = Some(meta.st_birthtime());
        }

        Self {
            dev: meta.dev(),
            ino: meta.ino(),
            size: meta.len(),
            nlink: meta.nlink(),
            blocks: meta.blocks(),
            mode: meta.mode(),
            flags,
            uid: meta.uid(),
            gid: meta.gid(),
            mtime: meta.mtime(),
            mtime_ns: meta.mtime_nsec(),
            ctime: meta.ctime(),
            ctime_ns: meta.ctime_nsec(),
            birthtime,
        }
    }

    /// The identity of the file.
    pub fn id(&self) -> FileId {
        FileId {
            dev: self.dev,
            ino: self.ino,
        }
    }

    /// Whether the file has more than one hard link.
    pub fn is_hard_linked(&self) -> bool {
        self.nlink > 1
    }
}

/// The metadata that makes two files with identical content non-equivalent.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MetadataFingerprint {
    /// POSIX permission bits.
    pub mode: u32,
    /// BSD file flags.
    pub flags: u32,
    /// Owner uid.
    pub uid: u32,
    /// Owner gid.
    pub gid: u32,
    /// The extended attributes, as `name` to a hash of the value.
    ///
    /// The list is behind a box, because most files have no extended
    /// attribute at all, and the list of a file that has none costs
    /// three words instead of a heap allocation.
    pub xattrs: Box<Vec<(String, String)>>,
    /// Whether an ACL is present.
    pub has_acl: bool,
}

impl MetadataFingerprint {
    /// Reads the fingerprint of a file.
    ///
    /// Returns `None` when the file cannot be read at all. A file that
    /// cannot be fingerprinted is never treated as equivalent to another.
    pub fn read(path: &Path) -> Option<Self> {
        let meta = std::fs::symlink_metadata(path).ok()?;
        let mut fingerprint = Self {
            mode: meta.mode() & 0o7777,
            flags: 0,
            uid: meta.uid(),
            gid: meta.gid(),
            xattrs: Box::new(Vec::new()),
            has_acl: false,
        };

        #[cfg(target_os = "macos")]
        {
            use std::os::macos::fs::MetadataExt;
            fingerprint.flags = meta.st_flags();
        }

        for (name, value) in list_xattrs(path) {
            if name == "com.apple.acl.text" || name.starts_with("com.apple.acl") {
                fingerprint.has_acl = true;
            }
            fingerprint.xattrs.push((name, value));
        }

        fingerprint.xattrs.sort();

        Some(fingerprint)
    }
}

/// Lists the extended attributes of a path, with a hash of each value.
///
/// The value itself is not kept: a resource fork can be hundreds of
/// megabytes, and only the question "is this the same fork" matters.
pub fn list_xattrs(path: &Path) -> Vec<(String, String)> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let Ok(c_path) = CString::new(path.as_os_str().as_bytes()) else {
        return Vec::new();
    };

    let mut out = Vec::new();
    let mut buffer = vec![0u8; 1024];

    loop {
        let needed = unsafe {
            libc::listxattr(
                c_path.as_ptr(),
                buffer.as_mut_ptr() as *mut libc::c_char,
                buffer.len(),
                0,
            )
        };
        if needed < 0 {
            return out;
        }
        let needed = needed as usize;
        if needed == 0 {
            return out;
        }
        if needed > buffer.len() {
            buffer.resize(needed, 0);
            continue;
        }

        let names: Vec<&[u8]> = buffer[..needed]
            .split(|b| *b == 0)
            .filter(|n| !n.is_empty())
            .collect();

        for name in names {
            let name = String::from_utf8_lossy(name).into_owned();
            let value_hash = xattr_value_hash(path, &name);
            out.push((name, value_hash));
        }

        return out;
    }
}

/// Hashes the value of one extended attribute.
fn xattr_value_hash(path: &Path, name: &str) -> String {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let Ok(c_path) = CString::new(path.as_os_str().as_bytes()) else {
        return "unreadable".into();
    };
    let Ok(c_name) = CString::new(name) else {
        return "unreadable".into();
    };

    let mut buffer = vec![0u8; 4096];
    let mut hasher = blake3::Hasher::new();

    loop {
        let read = unsafe {
            libc::getxattr(
                c_path.as_ptr(),
                c_name.as_ptr(),
                buffer.as_mut_ptr() as *mut libc::c_void,
                buffer.len(),
                0,
                0,
            )
        };
        if read < 0 {
            return "unreadable".into();
        }
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read as usize]);
        if (read as usize) < buffer.len() {
            break;
        }
    }

    hasher.finalize().to_hex().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn meta_of_a_real_file_has_an_identity() {
        let dir = std::env::temp_dir().join(format!("ds-meta-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("a.bin");
        std::fs::write(&file, b"hello").unwrap();

        let meta = std::fs::metadata(&file).unwrap();
        let read = FileMeta::read(&meta);
        assert_eq!(read.size, 5);
        assert!(read.ino > 0);
        assert_eq!(read.nlink, 1);
        assert!(!read.is_hard_linked());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn hard_links_share_an_identity() {
        let dir = std::env::temp_dir().join(format!("ds-link-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let a = dir.join("a.bin");
        let b = dir.join("b.bin");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::hard_link(&a, &b).unwrap();

        let ma = FileMeta::read(&std::fs::metadata(&a).unwrap());
        let mb = FileMeta::read(&std::fs::metadata(&b).unwrap());
        assert_eq!(ma.id(), mb.id());
        assert!(ma.is_hard_linked());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn fingerprint_reads_permissions() {
        let dir = std::env::temp_dir().join(format!("ds-fp-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("a.bin");
        std::fs::write(&file, b"hello").unwrap();

        let fp = MetadataFingerprint::read(&file).unwrap();
        assert_eq!(fp.mode, 0o644);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
