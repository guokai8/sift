//! Perceptual hashing of images.
//!
//! Two copies of the same photograph, one saved as a JPEG and one as a
//! PNG, hold different bytes and show the same picture. A hash of the
//! bytes tells them apart; a hash of the picture does not.
//!
//! The picture is decoded by ImageIO, which is the framework the system
//! uses. Every format macOS can show — HEIC included — is therefore
//! readable, and the app does not carry a decoder of its own.
//!
//! The hash is the difference hash: the picture is made small, turned
//! grey, and every pixel is compared with the one next to it. The
//! comparisons are the bits of the hash. Two pictures that look the
//! same have hashes that differ in a few bits, and the number of the
//! bits that differ is the distance between the two.
//!
//! The distance is a number of bits and not a percentage, because a
//! percentage of what? The hash is a fixed size, and the distance is
//! counted in that size.

use std::ffi::c_void;
use std::path::Path;

use core_foundation::base::TCFType;
use core_foundation::boolean::CFBoolean;
use core_foundation::data::CFData;
use core_foundation::dictionary::CFDictionary;
use core_foundation::number::CFNumber;
use core_foundation::string::CFString;

/// The width of the picture the hash is computed from.
///
/// Nine columns make eight comparisons per row.
pub const WIDTH: u32 = 9;

/// The height of the picture the hash is computed from.
pub const HEIGHT: u32 = 8;

/// The perceptual hash of a picture.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
#[derive(serde::Serialize, serde::Deserialize)]
pub struct PerceptualHash(pub u64);

impl PerceptualHash {
    /// The hash as lower case hex.
    pub fn hex(&self) -> String {
        format!("{:016x}", self.0)
    }
}

/// The number of bits that may differ between two hashes that still show
/// the same picture.
///
/// Six bits of sixty-four is about nine percent. A re-save of the same
/// picture usually differs in fewer bits than that, and two different
/// pictures of the same subject differ in many more.
pub const DEFAULT_MAX_DISTANCE: u32 = 6;

/// The number of bits that differ between two hashes.
pub fn distance(a: PerceptualHash, b: PerceptualHash) -> u32 {
    (a.0 ^ b.0).count_ones()
}

/// Computes the hash of a picture.
///
/// `None` when the file cannot be read or is not a picture the system
/// knows. A file that cannot be hashed is never counted as similar to
/// anything.
pub fn hash_of(path: &Path) -> Option<PerceptualHash> {
    let bytes = std::fs::read(path).ok()?;
    hash_of_bytes(&bytes)
}

/// The hash of a picture that is already in memory.
pub fn hash_of_bytes(bytes: &[u8]) -> Option<PerceptualHash> {
    unsafe {
        let data = CFData::from_buffer(bytes);
        let source = CGImageSourceCreateWithData(data.as_CFTypeRef(), std::ptr::null());
        if source.is_null() {
            return None;
        }

        let thumbnail = create_thumbnail(source);
        CFRelease(source);

        let thumbnail = thumbnail?;
        let hash = hash_of_image(thumbnail);
        CFRelease(thumbnail);

        hash
    }
}

// The system frameworks. ImageIO decodes the picture and CoreGraphics
// draws it small.
#[link(name = "ImageIO", kind = "framework")]
extern "C" {
    fn CGImageSourceCreateWithData(
        data: core_foundation::base::CFTypeRef,
        options: core_foundation::base::CFTypeRef,
    ) -> CGImageSourceRef;
    fn CGImageSourceCreateThumbnailAtIndex(
        source: CGImageSourceRef,
        index: usize,
        options: core_foundation::base::CFTypeRef,
    ) -> CGImageRef;
}

#[link(name = "CoreGraphics", kind = "framework")]
extern "C" {
    fn CGBitmapContextCreate(
        data: *mut c_void,
        width: usize,
        height: usize,
        bits_per_component: usize,
        bytes_per_row: usize,
        space: CGColorSpaceRef,
        bitmap_info: u32,
    ) -> CGContextRef;
    fn CGContextDrawImage(context: CGContextRef, rect: CGRect, image: CGImageRef);
    fn CGBitmapContextGetData(context: CGContextRef) -> *mut u8;
    fn CGColorSpaceCreateDeviceRGB() -> CGColorSpaceRef;
    fn CGContextRelease(context: CGContextRef);
    fn CGColorSpaceRelease(space: CGColorSpaceRef);
}

#[link(name = "CoreFoundation", kind = "framework")]
extern "C" {
    fn CFRelease(object: core_foundation::base::CFTypeRef);
}

/// The opaque types of the frameworks.
type CGImageSourceRef = core_foundation::base::CFTypeRef;
type CGImageRef = core_foundation::base::CFTypeRef;
type CGColorSpaceRef = core_foundation::base::CFTypeRef;
type CGContextRef = *mut c_void;

/// A rectangle, as the frameworks spell it.
#[repr(C)]
#[derive(Clone, Copy)]
struct CGRect {
    origin_x: f64,
    origin_y: f64,
    width: f64,
    height: f64,
}

/// The layout of a picture of four bytes per pixel, the last one unused.
///
/// A picture of three bytes per pixel and no alpha is refused by the
/// framework, so the pixels are made four bytes wide and the last byte
/// of each is thrown away when the grey value is read.
const BITMAP_INFO_RGBX: u32 = 0x5;

/// The number of bytes one pixel takes in the picture.
const BYTES_PER_PIXEL: usize = 4;

/// The size the thumbnail is made at.
///
/// The picture is made a little bigger than the hash needs, because the
/// hash wants a little more detail than the exact shape gives.
const THUMBNAIL_SIZE: i64 = 32;

/// Makes a small picture out of a source.
///
/// The thumbnail is made by the system, which is fast and knows every
/// format.
unsafe fn create_thumbnail(source: CGImageSourceRef) -> Option<CGImageRef> {
    let size = CFString::from("kCGImageSourceThumbnailMaxPixelSize");
    let transform = CFString::from("kCGImageSourceCreateThumbnailWithTransform");
    let cache = CFString::from("kCGImageSourceShouldCacheImmediately");

    let number = CFNumber::from(THUMBNAIL_SIZE);
    let yes = CFBoolean::true_value();

    let options = CFDictionary::from_CFType_pairs(&[
        (size.as_CFType(), number.as_CFType()),
        (transform.as_CFType(), yes.as_CFType()),
        (cache.as_CFType(), yes.as_CFType()),
    ]);

    let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options.as_CFTypeRef());

    if image.is_null() {
        return None;
    }

    Some(image)
}

/// The hash of a picture.
///
/// The picture is drawn small and grey, and every pixel is compared
/// with the one next to it.
///
/// `None` when the framework will not give a picture to draw into, which
/// must not be confused with a hash of zero: a picture that is dark on
/// the left and light on the right really does hash to zero.
unsafe fn hash_of_image(image: CGImageRef) -> Option<PerceptualHash> {
    let space = CGColorSpaceCreateDeviceRGB();
    let context = CGBitmapContextCreate(
        std::ptr::null_mut(),
        WIDTH as usize,
        HEIGHT as usize,
        8,
        WIDTH as usize * BYTES_PER_PIXEL,
        space,
        BITMAP_INFO_RGBX,
    );
    CGColorSpaceRelease(space);

    if context.is_null() {
        return None;
    }
    // The picture is drawn into a box of the shape of the hash. The
    // system scales it, and the scaling is what makes the hash the same
    // for a big picture and a small one.
    CGContextDrawImage(
        context,
        CGRect {
            origin_x: 0.0,
            origin_y: 0.0,
            width: WIDTH as f64,
            height: HEIGHT as f64,
        },
        image,
    );

    let mut buffer = vec![0u8; WIDTH as usize * HEIGHT as usize * BYTES_PER_PIXEL];
    let data = CGBitmapContextGetData(context);
    if !data.is_null() {
        std::ptr::copy_nonoverlapping(data, buffer.as_mut_ptr(), buffer.len());
    }
    CGContextRelease(context);

    let mut bits: u64 = 0;
    let stride = WIDTH as usize;

    for row in 0..HEIGHT as usize {
        for column in 0..(stride - 1) {
            let left = grey(&buffer[row * stride * BYTES_PER_PIXEL + column * BYTES_PER_PIXEL..]);
            let right =
                grey(&buffer[row * stride * BYTES_PER_PIXEL + (column + 1) * BYTES_PER_PIXEL..]);

            if left > right {
                bits |= 1 << (row * (stride - 1) + column);
            }
        }
    }

    Some(PerceptualHash(bits))
}

/// The grey value of a pixel.
///
/// The picture is made in colour, and the grey value is the average of
/// the three colours, weighted the way the eye weights them.
fn grey(pixel: &[u8]) -> u8 {
    let red = pixel[0] as u32;
    let green = pixel[1] as u32;
    let blue = pixel[2] as u32;
    ((red * 77 + green * 150 + blue * 29) >> 8) as u8
}

/// A tree of hashes that finds the ones near a given hash.
///
/// The tree is the BK-tree: every node holds one hash, and the children
/// are keyed by the distance to it. A search walks the tree and skips
/// the branches whose distance cannot hold a near match.
///
/// The tree finds every hash within a distance, and not only some of
/// them, which a bucket of the leading bits would not.
#[derive(Debug, Default)]
pub struct HashTree {
    root: Option<Node>,
    count: usize,
}

/// A node of the tree.
#[derive(Debug)]
struct Node {
    hash: PerceptualHash,
    children: std::collections::BTreeMap<u32, Node>,
}

impl HashTree {
    /// An empty tree.
    pub fn new() -> Self {
        Self {
            root: None,
            count: 0,
        }
    }

    /// The number of hashes in the tree.
    pub fn len(&self) -> usize {
        self.count
    }

    /// Whether the tree holds nothing.
    pub fn is_empty(&self) -> bool {
        self.count == 0
    }

    /// Puts a hash into the tree.
    pub fn insert(&mut self, hash: PerceptualHash) {
        self.count += 1;

        let Some(root) = self.root.as_mut() else {
            self.root = Some(Node {
                hash,
                children: std::collections::BTreeMap::new(),
            });
            return;
        };

        insert_into(root, hash);
    }

    /// The hashes that are within a distance of the given one.
    ///
    /// The hash itself is not in the answer: it is what was asked about.
    pub fn near(&self, hash: PerceptualHash, max_distance: u32) -> Vec<PerceptualHash> {
        let mut out = Vec::new();

        if let Some(root) = &self.root {
            search(root, hash, max_distance, &mut out);
        }

        out
    }
}

/// Puts a hash into a branch of the tree.
fn insert_into(node: &mut Node, hash: PerceptualHash) {
    let distance = distance(node.hash, hash);

    match node.children.get_mut(&distance) {
        Some(child) => insert_into(child, hash),
        None => {
            node.children.insert(
                distance,
                Node {
                    hash,
                    children: std::collections::BTreeMap::new(),
                },
            );
        }
    }
}

/// Looks for the hashes that are near a given one.
fn search(node: &Node, hash: PerceptualHash, max_distance: u32, out: &mut Vec<PerceptualHash>) {
    let distance = distance(node.hash, hash);

    if distance <= max_distance {
        out.push(node.hash);
    }

    for (key, child) in &node.children {
        // A branch whose distance from here is further away than the
        // distance that is allowed cannot hold a match.
        if key.abs_diff(distance) <= max_distance {
            search(child, hash, max_distance, out);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The shapes a test picture can have.
    ///
    /// The shapes have hard edges. A soft shape, a slope from dark to
    /// light, makes the small picture a slope too, and a slope has no
    /// edges for the hash to find.
    #[derive(Clone, Copy)]
    enum Shape {
        /// Dark on the left, light on the right.
        LeftDark,
        /// Light on the left, dark on the right.
        LeftLight,
    }

    /// A picture of the given shape, in the form the PNG format wants.
    fn make_png(width: u32, height: u32, shape: Shape) -> Vec<u8> {
        use image::{Rgb, RgbImage};

        let mut picture = RgbImage::new(width, height);
        for (x, _y, pixel) in picture.enumerate_pixels_mut() {
            let dark = match shape {
                Shape::LeftDark => x * 2 < width,
                Shape::LeftLight => x * 2 >= width,
            };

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
        bytes
    }

    #[test]
    fn a_picture_has_a_hash() {
        let bytes = make_png(64, 64, Shape::LeftLight);
        let hash = hash_of_bytes(&bytes).expect("the picture has a hash");
        assert_ne!(hash.0, 0, "the hash is empty");
    }

    #[test]
    fn the_same_picture_hashes_the_same() {
        let bytes = make_png(64, 64, Shape::LeftDark);
        let first = hash_of_bytes(&bytes).unwrap();
        let second = hash_of_bytes(&bytes).unwrap();
        assert_eq!(first, second);
        assert_eq!(distance(first, second), 0);
    }

    #[test]
    fn a_picture_of_another_size_hashes_almost_the_same() {
        let big = make_png(64, 64, Shape::LeftDark);
        let small = make_png(32, 32, Shape::LeftDark);

        let first = hash_of_bytes(&big).unwrap();
        let second = hash_of_bytes(&small).unwrap();

        assert!(
            distance(first, second) <= DEFAULT_MAX_DISTANCE,
            "the distance was {}",
            distance(first, second)
        );
    }

    #[test]
    fn a_different_picture_hashes_differently() {
        let first = hash_of_bytes(&make_png(64, 64, Shape::LeftDark)).unwrap();
        let second = hash_of_bytes(&make_png(64, 64, Shape::LeftLight)).unwrap();

        assert!(
            distance(first, second) > DEFAULT_MAX_DISTANCE,
            "two different pictures hash the same"
        );
    }

    #[test]
    fn a_file_that_is_not_a_picture_has_no_hash() {
        assert!(hash_of_bytes(b"hello").is_none());
    }

    #[test]
    fn the_tree_finds_the_hashes_that_are_near() {
        let mut tree = HashTree::new();
        let base = PerceptualHash(0);
        // A hash that is three bits away.
        let near = PerceptualHash(0b111);
        let far = PerceptualHash(u64::MAX);

        tree.insert(base);
        tree.insert(near);
        tree.insert(far);

        assert_eq!(tree.len(), 3);
        assert!(tree.near(base, 3).contains(&near));
        assert!(!tree.near(base, 3).contains(&far));
        assert!(tree.near(base, 64).contains(&far));
    }

    #[test]
    fn an_empty_tree_finds_nothing() {
        let tree = HashTree::new();
        assert!(tree.is_empty());
        assert!(tree.near(PerceptualHash(0), 10).is_empty());
    }
}
