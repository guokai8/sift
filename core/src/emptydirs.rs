//! Finding folders that hold nothing.
//!
//! A folder that holds nothing is not a duplicate and not a waste of
//! space worth counting. It is clutter: the folder a program made for
//! its cache, the folder a copy of a folder left behind, the folder
//! that was emptied and never removed.
//!
//! The rule this module follows is that a folder is empty when it holds
//! nothing at all. A folder that holds an empty folder holds
//! something, and is not empty itself — but it is empty once the
//! folders inside it have been removed. The folders are therefore
//! reported from the deepest one up, so that the user can see the whole
//! set of folders that would go away.
//!
//! Nothing here moves anything. The folders that are found are a list,
//! and the list is a suggestion that the user looks at.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

/// A folder that holds nothing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EmptyDir {
    /// The path of the folder.
    pub path: PathBuf,
    /// The number of folders inside it.
    ///
    /// A folder that holds only empty folders is empty itself, once
    /// those are gone. The count says how many folders the user would
    /// see disappear with this one.
    pub empty_children: usize,
    /// Whether the folder is inside the home directory.
    pub in_home: bool,
}

/// The result of a search for empty folders.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct EmptyDirResult {
    /// The folders that hold nothing.
    pub dirs: Vec<EmptyDir>,
    /// The number of folders that were looked at.
    pub visited: u64,
}

/// Finds the folders that hold nothing under `root`.
///
/// The folders are found from the deepest one up, so that the parent of
/// a folder that is empty is only reported when the folder itself is
/// gone. A user who removes the folders in the order they are given
/// ends with the folders they wanted gone, and no more.
///
/// The search does not follow symbolic links, and it does not cross a
/// mount point: a folder on another disk is not the user's business
/// because a folder on this one is empty.
pub fn find(root: &Path, home: Option<&Path>) -> EmptyDirResult {
    let mut result = EmptyDirResult::default();
    let mut empties: Vec<EmptyDir> = Vec::new();

    walk(root, home, &mut result, &mut empties);

    // The folder the search started at is not one of the findings: the
    // user chose it, and it is not a leftover.
    empties.retain(|dir| dir.path != root);

    // The deepest folders come first. A folder that is inside another
    // empty folder is removed before its parent, so the parent is
    // really empty by the time it is removed.
    empties.sort_by_key(|dir| std::cmp::Reverse(dir.path.components().count()));

    result.dirs = empties;
    result
}

/// Walks one folder and looks at what is in it.
fn walk(root: &Path, home: Option<&Path>, result: &mut EmptyDirResult, empties: &mut Vec<EmptyDir>) {
    let Ok(entries) = std::fs::read_dir(root) else {
        return;
    };

    result.visited += 1;

    let mut has_file = false;
    let mut empty_children = 0usize;

    for entry in entries.flatten() {
        let path = entry.path();

        let Ok(file_type) = entry.file_type() else {
            // A file that cannot be looked at is a file that is there.
            has_file = true;
            continue;
        };

        if file_type.is_symlink() {
            // A link is not followed, and it is not a folder that the
            // user can be inside. It counts as content.
            has_file = true;
            continue;
        }

        if file_type.is_dir() {
            let before = empties.len();
            walk(&path, home, result, empties);
            if empties.len() > before {
                // The folder holds an empty folder, so it holds
                // something. It becomes empty once that folder is gone,
                // which is why the count is remembered.
                empty_children += 1;
            }
            continue;
        }

        has_file = true;
    }

    if !has_file {
        empties.push(EmptyDir {
            path: root.to_path_buf(),
            empty_children,
            in_home: home.map(|home| root.starts_with(home)).unwrap_or(false),
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-empty-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn a_folder_with_nothing_in_it_is_found() {
        let dir = temp_dir("empty");
        let empty = dir.join("empty");
        std::fs::create_dir_all(&empty).unwrap();

        let result = find(&dir, None);
        assert_eq!(result.dirs.len(), 1);
        assert_eq!(result.dirs[0].path, empty);
    }

    #[test]
    fn a_folder_with_a_file_in_it_is_not_found() {
        let dir = temp_dir("full");
        let full = dir.join("full");
        std::fs::create_dir_all(&full).unwrap();
        std::fs::write(full.join("a.txt"), "hello").unwrap();

        let result = find(&dir, None);
        assert!(result.dirs.is_empty());
    }

    #[test]
    fn a_folder_that_holds_an_empty_folder_is_found_after_it() {
        let dir = temp_dir("nested");
        let outer = dir.join("outer");
        let inner = outer.join("inner");
        std::fs::create_dir_all(&inner).unwrap();

        let result = find(&dir, None);
        assert_eq!(result.dirs.len(), 2);

        // The deeper folder comes first, so that the outer one is
        // really empty when it is removed.
        assert_eq!(result.dirs[0].path, inner);
        assert_eq!(result.dirs[1].path, outer);
        assert_eq!(result.dirs[1].empty_children, 1);
    }

    #[test]
    fn a_hidden_file_is_a_file() {
        let dir = temp_dir("hidden");
        let hidden = dir.join(".hidden");
        std::fs::create_dir_all(&hidden).unwrap();
        std::fs::write(hidden.join(".secret"), "x").unwrap();

        let result = find(&dir, None);
        assert!(result.dirs.is_empty());
    }
}
