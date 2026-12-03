//! Finding pictures that look the same.
//!
//! A duplicate finder answers one question: are these two files the
//! same bytes? A picture can be the same picture and different bytes:
//! a photograph saved once as a JPEG and once as a HEIC, a screenshot
//! cropped a little, a picture that was scaled down. The bytes differ,
//! so the duplicate finder does not see them, and the disk space is
//! still spent twice.
//!
//! This module answers the other question: do these two pictures look
//! the same? The answer is a number — the distance between the
//! perceptual hashes — and the pictures are put into groups of the ones
//! that are close to each other.
//!
//! The distance is only a number of differing bits. It says nothing
//! about the pictures themselves, and a group of pictures that are
//! close to each other is a suggestion to look, not a verdict.

use std::collections::HashMap;
use std::path::{Path, PathBuf};

use rayon::prelude::*;
use serde::{Deserialize, Serialize};

use crate::perceptual::{distance, hash_of, HashTree, PerceptualHash};

/// The extensions of the files that are pictures.
///
/// The list is the one the app uses for its own filter, so that a file
/// the app calls a picture is a file this module looks at.
pub const IMAGE_EXTENSIONS: &[&str] = &[
    "jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp", "raw", "dng", "svg",
    "psd", "avif", "ico",
];

/// Whether a path is a picture, by its name.
pub fn is_image(path: &Path) -> bool {
    path.extension()
        .map(|extension| {
            let extension = extension.to_string_lossy().to_lowercase();
            IMAGE_EXTENSIONS.contains(&extension.as_str())
        })
        .unwrap_or(false)
}

/// A picture that was hashed.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimilarMember {
    /// The path of the picture.
    pub path: PathBuf,
    /// The perceptual hash of the picture.
    pub hash: PerceptualHash,
    /// The logical size of the picture.
    pub size: u64,
    /// The volume the picture lives on.
    pub volume: u32,
}

/// A set of pictures that look the same.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SimilarGroup {
    /// The id of the group.
    pub id: u64,
    /// The pictures in the group.
    pub members: Vec<SimilarMember>,
    /// The largest distance between two pictures of the group.
    ///
    /// The group is built by chains: one picture is near a second, and
    /// the second is near a third. The largest distance in the group is
    /// therefore how far apart the ends of the chain are, and it is the
    /// number that says how much the group should be trusted.
    pub distance: u32,
}

impl SimilarGroup {
    /// The number of the pictures in the group.
    pub fn len(&self) -> usize {
        self.members.len()
    }

    /// Whether the group holds nothing.
    pub fn is_empty(&self) -> bool {
        self.members.is_empty()
    }

    /// The bytes that the extra copies of the group take.
    ///
    /// One copy of each picture is kept, so the space that could be
    /// freed is the size of the group minus the size of one copy of
    /// each distinct picture.
    pub fn reclaimable(&self) -> u64 {
        let mut seen = std::collections::HashSet::new();
        let mut total = 0;

        for member in &self.members {
            if seen.insert(member.hash) {
                total += member.size;
            }
        }

        total
    }
}

/// The result of a similar-picture search.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct SimilarResult {
    /// The groups of pictures that look the same.
    pub groups: Vec<SimilarGroup>,
    /// The number of pictures that were hashed.
    pub hashed: u64,
    /// The number of pictures that could not be hashed.
    pub unreadable: u64,
}

/// Groups the pictures that look the same.
///
/// `paths` are the pictures to look at. Every picture that cannot be
/// hashed is left out: a file that could not be read is never counted
/// as similar to anything.
///
/// `max_distance` is how many bits may differ between two pictures that
/// are still called the same. Zero means the pictures must have the
/// very same hash.
pub fn group(paths: &[PathBuf], volume: u32, max_distance: u32) -> SimilarResult {
    let max_distance = max_distance.min(64);

    // The pictures are hashed in parallel. The hashing decodes a picture
    // and makes it small, which is work the cores can share.
    let hashed: Vec<(PathBuf, PerceptualHash, u64)> = paths
        .par_iter()
        .filter(|path| is_image(path))
        .filter_map(|path| {
            let hash = hash_of(path)?;
            let size = std::fs::metadata(path).map(|meta| meta.len()).unwrap_or(0);
            Some((path.clone(), hash, size))
        })
        .collect();

    let unreadable = (paths.iter().filter(|path| is_image(path)).count() - hashed.len()) as u64;

    // The tree finds the pictures that are near each other. Every picture
    // is asked about, and the pictures that are found are joined to it.
    //
    // The same hash may belong to more than one picture, so the hash is
    // looked up in a table that holds every picture with that hash.
    let mut by_hash: HashMap<PerceptualHash, Vec<usize>> = HashMap::new();
    for (index, (_, hash, _)) in hashed.iter().enumerate() {
        by_hash.entry(*hash).or_default().push(index);
    }

    let mut tree = HashTree::new();
    for (_, hash, _) in &hashed {
        tree.insert(*hash);
    }

    let mut union = UnionFind::new(hashed.len());
    for (index, (_, hash, _)) in hashed.iter().enumerate() {
        for near in tree.near(*hash, max_distance) {
            let Some(neighbours) = by_hash.get(&near) else {
                continue;
            };

            for other in neighbours {
                if *other <= index {
                    continue;
                }
                union.join(index, *other);
            }
        }
    }

    let mut buckets: HashMap<usize, Vec<usize>> = HashMap::new();
    for index in 0..hashed.len() {
        buckets.entry(union.find(index)).or_default().push(index);
    }

    let mut groups: Vec<SimilarGroup> = buckets
        .into_values()
        .filter(|members| members.len() > 1)
        .map(|members| {
            let distance = members
                .iter()
                .flat_map(|left| members.iter().map(move |right| (left, right)))
                .map(|(left, right)| distance(hashed[*left].1, hashed[*right].1))
                .max()
                .unwrap_or(0);

            SimilarGroup {
                id: 0,
                members: members
                    .iter()
                    .map(|index| SimilarMember {
                        path: hashed[*index].0.clone(),
                        hash: hashed[*index].1,
                        size: hashed[*index].2,
                        volume,
                    })
                    .collect(),
                distance,
            }
        })
        .collect();

    // The groups are numbered and ordered, so that the same scan gives
    // the same numbers and the same order every time.
    groups.sort_by(|a, b| {
        b.reclaimable()
            .cmp(&a.reclaimable())
            .then_with(|| a.members[0].path.cmp(&b.members[0].path))
    });
    for (index, group) in groups.iter_mut().enumerate() {
        group.id = index as u64 + 1;
    }

    SimilarResult {
        groups,
        hashed: hashed.len() as u64,
        unreadable,
    }
}

/// A set of things that are joined into groups.
struct UnionFind {
    parents: Vec<usize>,
}

impl UnionFind {
    /// A set of `count` things, each on its own.
    fn new(count: usize) -> Self {
        Self {
            parents: (0..count).collect(),
        }
    }

    /// The group a thing belongs to.
    fn find(&mut self, index: usize) -> usize {
        let mut root = index;
        while self.parents[root] != root {
            root = self.parents[root];
        }

        // The path is shortened on the way out, so that a long chain does
        // not make the next lookup long as well.
        let mut current = index;
        while self.parents[current] != root {
            let next = self.parents[current];
            self.parents[current] = root;
            current = next;
        }

        root
    }

    /// Puts two things in the same group.
    fn join(&mut self, left: usize, right: usize) {
        let left_root = self.find(left);
        let right_root = self.find(right);
        if left_root != right_root {
            self.parents[right_root] = left_root;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::perceptual::DEFAULT_MAX_DISTANCE;

    /// A picture with a hard edge, in the form the PNG format wants.
    fn make_png(path: &Path, light_on_left: bool) {
        use image::{Rgb, RgbImage};

        let mut picture = RgbImage::new(64, 64);
        for (x, _y, pixel) in picture.enumerate_pixels_mut() {
            let dark = if light_on_left { x * 2 >= 64 } else { x * 2 < 64 };
            *pixel = if dark {
                Rgb([0, 0, 0])
            } else {
                Rgb([255, 255, 255])
            };
        }

        let mut bytes = Vec::new();
        image::DynamicImage::ImageRgb8(picture)
            .write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png)
            .unwrap();
        std::fs::write(path, bytes).unwrap();
    }

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-similar-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn the_pictures_that_look_the_same_are_grouped() {
        let dir = temp_dir("group");
        let first = dir.join("first.png");
        let second = dir.join("second.png");
        let third = dir.join("third.png");

        make_png(&first, true);
        make_png(&second, true);
        make_png(&third, false);

        let paths = vec![first.clone(), second.clone(), third.clone()];
        let result = group(&paths, 0, DEFAULT_MAX_DISTANCE);

        assert_eq!(result.groups.len(), 1, "there was more than one group");
        assert_eq!(result.groups[0].len(), 2);
        assert_eq!(result.groups[0].members[0].path, first);
        assert_eq!(result.groups[0].members[1].path, second);
    }

    #[test]
    fn a_picture_that_is_alone_is_not_a_group() {
        let dir = temp_dir("alone");
        let only = dir.join("only.png");
        make_png(&only, true);

        let result = group(&[only], 0, DEFAULT_MAX_DISTANCE);
        assert!(result.groups.is_empty());
    }

    #[test]
    fn a_file_that_is_not_a_picture_is_left_out() {
        let dir = temp_dir("notimage");
        let text = dir.join("notes.txt");
        std::fs::write(&text, "hello").unwrap();

        let result = group(&[text], 0, DEFAULT_MAX_DISTANCE);
        assert!(result.groups.is_empty());
        assert_eq!(result.hashed, 0);
    }

    #[test]
    fn the_image_extensions_are_recognised() {
        assert!(is_image(Path::new("a/b/photo.HEIC")));
        assert!(is_image(Path::new("photo.png")));
        assert!(!is_image(Path::new("notes.txt")));
        assert!(!is_image(Path::new("noextension")));
    }
}
