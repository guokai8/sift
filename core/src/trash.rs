//! Moving a file to the Trash.
//!
//! macOS keeps the Trash of the volume the system starts from in
//! `~/.Trash`, and the Trash of every other volume in a `.Trashes`
//! directory on that volume. A file is moved there and not deleted: the
//! user can put it back.
//!
//! The name is made unique, because two files of the same name can live
//! in the Trash at once. The name that is taken gets " 2", " 3" and so
//! on, the way the Finder does it.
//!
//! The mount table is asked where the Trash is, and not the path itself:
//! a path on the system volume of an APFS disk is really on the data
//! volume, which is mounted at `/System/Volumes/Data`.

use std::ffi::CStr;
use std::path::{Path, PathBuf};

/// The directory the Trash of the volume a path is on is in.
///
/// `None` when the Trash cannot be found, which happens when the mount
/// table cannot be read.
pub fn trash_dir(path: &Path, home: Option<&Path>) -> Option<PathBuf> {
    let mount = mount_point_for(path)?;

    // The volume the system starts from has its Trash in the home
    // directory. Every other volume has its own, on the volume itself,
    // so that the Trash travels with the disk.
    if mount == Path::new("/") {
        return home.map(|home| home.join(".Trash"));
    }

    // The directory is named after the user, so that two users of the
    // same disk do not see each other's files.
    Some(mount.join(".Trashes").join(user_id().to_string()))
}

/// The mount point of the volume a path is on.
///
/// The mount table is asked, and the longest match wins: a path under
/// `/Volumes/Backup` is on that volume and not on the volume the system
/// starts from.
pub fn mount_point_for(path: &Path) -> Option<PathBuf> {
    let mut buffer: *mut libc::statfs = std::ptr::null_mut();
    let count = unsafe { libc::getmntinfo(&mut buffer, libc::MNT_NOWAIT) };
    if count <= 0 {
        return None;
    }

    let entries = unsafe { std::slice::from_raw_parts(buffer, count as usize) };
    let text = path.to_string_lossy();

    let mut best: Option<(usize, PathBuf)> = None;

    for entry in entries {
        let mount = unsafe { CStr::from_ptr(entry.f_mntonname.as_ptr()) }.to_string_lossy();
        if mount.is_empty() {
            continue;
        }

        // The mount point has to be the path itself or a directory that
        // holds it. A mount point of `/` holds everything, but it is the
        // shortest of them and it therefore loses to a longer one.
        let fits = if mount == "/" {
            text.starts_with('/')
        } else {
            text.starts_with(mount.as_ref()) && text[mount.len()..].starts_with('/')
        };

        if fits && best.as_ref().map(|(len, _)| mount.len() > *len).unwrap_or(true) {
            best = Some((mount.len(), PathBuf::from(mount.as_ref())));
        }
    }

    best.map(|(_, path)| path)
}

/// Moves a file or a folder to the Trash, and answers where it went.
///
/// The file is moved and not copied: a copy in the Trash and the
/// original on the disk would be two copies of the same file, which is
/// the one thing this app exists to get rid of.
pub fn move_to_trash(path: &Path, home: Option<&Path>) -> std::io::Result<PathBuf> {
    let directory = trash_dir(path, home)
        .ok_or_else(|| std::io::Error::other("the Trash of this volume cannot be found"))?;

    std::fs::create_dir_all(&directory)?;

    let name = path
        .file_name()
        .ok_or_else(|| std::io::Error::other("the file has no name"))?;

    let target = unique_name(&directory, name);
    std::fs::rename(path, &target)?;
    Ok(target)
}

/// A name in the Trash that nothing is holding yet.
///
/// The name that is taken gets " 2", " 3" and so on, the way the
/// Finder does it.
fn unique_name(directory: &Path, name: &std::ffi::OsStr) -> PathBuf {
    let candidate = directory.join(name);
    if !candidate.exists() {
        return candidate;
    }

    let path = Path::new(name);
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_default();
    let extension = path.extension().map(|s| s.to_string_lossy().into_owned());

    for counter in 2..10_000 {
        let file = match &extension {
            Some(extension) => format!("{stem} {counter}.{extension}"),
            None => format!("{stem} {counter}"),
        };
        let candidate = directory.join(file);
        if !candidate.exists() {
            return candidate;
        }
    }

    candidate
}

/// Puts a file that was moved to the Trash back where it was.
///
/// The file goes back to the path it was moved from, and not to a
/// folder of its own. The path has to be free: a file that is put back
/// over a file that is there would lose that file, and nothing is
/// worth that.
///
/// The folder the file was in is made again when it is not there, so
/// that a file that was in a folder that has since been removed is not
/// lost with it.
pub fn restore_from_trash(trash_path: &Path, original_path: &Path) -> std::io::Result<()> {
    if !trash_path.exists() {
        return Err(std::io::Error::other(
            "the file is no longer in the Trash",
        ));
    }

    if original_path.exists() {
        return Err(std::io::Error::other(
            "there is already a file at that place",
        ));
    }

    if let Some(parent) = original_path.parent() {
        if !parent.exists() {
            std::fs::create_dir_all(parent)?;
        }
    }

    std::fs::rename(trash_path, original_path)?;

    Ok(())
}

/// Puts a file that was put back in the Trash.
///
/// This is the redo of a move that was put back. The file goes to the
/// Trash of the volume it belongs to, and it keeps its name there.
///
/// The place the file was at has to be free: a file that is moved over
/// another one would lose that file.
pub fn move_back_to_trash(path: &Path, home: Option<&Path>) -> std::io::Result<PathBuf> {
    if !path.exists() {
        return Err(std::io::Error::other("the file is not there"));
    }

    move_to_trash(path, home)
}

/// The id of the user, which names the Trash of a volume.
fn user_id() -> u32 {
    unsafe { libc::getuid() }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-trash-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn the_trash_of_a_path_on_the_system_volume_is_in_the_home() {
        let home = temp_dir("home");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let trash = trash_dir(&file, Some(&home)).unwrap();
        assert!(
            trash.starts_with("/") && trash.to_string_lossy().contains(".Trash"),
            "the trash was {}",
            trash.display()
        );

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_file_is_moved_to_the_trash_and_keeps_its_name() {
        let home = temp_dir("move");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();
        assert!(moved.exists(), "the file is not in the Trash");
        assert!(!file.exists(), "the file is still where it was");
        assert_eq!(
            moved.file_name().map(|n| n.to_string_lossy().into_owned()),
            Some("a.txt".to_string())
        );

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_name_that_is_taken_gets_a_number() {
        let home = temp_dir("taken");
        let trash = home.join(".Trash");
        std::fs::create_dir_all(&trash).unwrap();
        std::fs::write(trash.join("a.txt"), b"old").unwrap();

        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();
        assert_eq!(
            moved.file_name().map(|n| n.to_string_lossy().into_owned()),
            Some("a 2.txt".to_string()),
            "the name in the Trash is not the Finder's"
        );

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn the_mount_point_of_a_path_is_found() {
        let mount = mount_point_for(Path::new("/")).unwrap();
        assert_eq!(mount, Path::new("/"));
    }

    #[test]
    fn a_file_is_put_back_where_it_was() {
        let home = temp_dir("restore");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();

        restore_from_trash(&moved, &file).unwrap();

        assert!(file.exists(), "the file did not go back");
        assert!(!moved.exists(), "the file is still in the Trash");
        assert_eq!(std::fs::read(&file).unwrap(), b"hello");

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_file_is_not_put_over_a_file_that_is_there() {
        let home = temp_dir("restore-busy");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();

        // Something else took the place in the meantime.
        std::fs::write(&file, b"new").unwrap();

        let result = restore_from_trash(&moved, &file);

        assert!(result.is_err(), "the file was put over another one");
        assert!(moved.exists(), "the file was taken out of the Trash");
        assert_eq!(std::fs::read(&file).unwrap(), b"new");

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_file_put_back_can_go_to_the_trash_again() {
        let home = temp_dir("redo");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();
        restore_from_trash(&moved, &file).unwrap();

        let moved_again = move_back_to_trash(&file, Some(&home)).unwrap();

        assert!(moved_again.exists(), "the file is not in the Trash again");
        assert!(!file.exists(), "the file is still where it was");
        assert_eq!(std::fs::read(&moved_again).unwrap(), b"hello");

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_file_that_is_not_there_cannot_go_to_the_trash() {
        let home = temp_dir("redo-gone");
        let file = home.join("a.txt");

        let result = move_back_to_trash(&file, Some(&home));

        assert!(result.is_err(), "a file that is not there was moved");

        let _ = std::fs::remove_dir_all(&home);
    }

    #[test]
    fn a_file_is_not_put_back_when_it_is_no_longer_in_the_trash() {
        let home = temp_dir("restore-gone");
        let file = home.join("a.txt");
        std::fs::write(&file, b"hello").unwrap();

        let moved = move_to_trash(&file, Some(&home)).unwrap();
        std::fs::remove_file(&moved).unwrap();

        let result = restore_from_trash(&moved, &file);

        assert!(result.is_err(), "a file that is gone was put back");
        assert!(!file.exists());

        let _ = std::fs::remove_dir_all(&home);
    }
}
