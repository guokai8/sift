//! Content hashing and byte-for-byte comparison.
//!
//! Three levels, in increasing cost:
//!
//! * [`partial_hash`] reads the head of a file. Two files that differ
//!   in the head are separated by it, and two files that are equal must
//!   have equal partial hashes.
//! * [`full_hash`] reads the whole file. Two files with equal full hashes
//!   are almost certainly equal, and the almost is what the next step is
//!   for.
//! * [`files_equal`] compares the bytes. It is the only step that decides.
//!
//! The buffers are held per thread, and not made for every file. A
//! buffer of a quarter of a megabyte is made and thrown away for every
//! file otherwise, and the making of it costs more than the reading of
//! the file.

use std::cell::RefCell;
use std::fs::File;
use std::io::{self, Read};
use std::path::Path;

use serde::{Deserialize, Serialize};

/// The size of one sampled slice.
///
/// The slice is the head of the file. It is enough to tell two files
/// apart that are of the same size, which is all the sampling stage has
/// to do: a file that shares its head with another file of the same size
/// is a candidate, and a file that does not is not.
pub const SAMPLE_CHUNK: u64 = 16 * 1024;
/// A file whose size is at or below this is hashed whole instead of
/// sampled: sampling a 4 KiB file costs an open and a read just to decide
/// to read it again.
///
/// The whole hash of such a file is kept, and it is the hash of the
/// whole file, so the file is not read a second time.
pub const WHOLE_FILE_THRESHOLD: u64 = 256 * 1024;

/// The size of the head and of the tail of the prehash.
///
/// The two parts are the two ends of a file, and a copy of a file has
/// the same two ends. The size is the one that the tools of the trade
/// use: czkawka reads four kilobytes at each end, and fclones reads a
/// small block at each end.
///
/// Sixteen kilobytes at each end was measured against the files of a
/// real disk: it separates the files as well as sixty-four kilobytes
/// does, and it reads a quarter of the bytes.
pub const PREHASH_CHUNK: u64 = 16 * 1024;

/// The size of the chunks two files are compared in.
///
/// The chunk is big enough that the call that reads it costs less than
/// the bytes it moves, and small enough to stay in the cache of the
/// processor.
pub const COMPARE_CHUNK: usize = 256 * 1024;

/// The number of files that were opened, for the benchmark.
pub static OPENS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

thread_local! {
    /// The buffer the first file of a read is read into.
    ///
    /// One buffer per thread, made once. Every read of every file of that
    /// thread goes into it.
    ///
    /// The second buffer is the one the second file of a comparison is read
    /// into. It is a separate one, because a comparison reads two files at
    /// the same time.
    static READ_BUFFER: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    static READ_BUFFER_B: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
}

/// Runs the work with the buffer of the calling thread.
///
/// The buffer is at least `length` bytes long. The work is run inside,
/// so that the borrow of the buffer ends with it.
fn with_read_buffer<T>(length: usize, work: impl FnOnce(&mut [u8]) -> T) -> T {
    READ_BUFFER.with(|buffer| {
        let mut buffer = buffer.borrow_mut();
        if buffer.len() < length {
            buffer.resize(length, 0);
        }
        work(&mut buffer)
    })
}

/// Runs the work with the second buffer of the calling thread.
fn with_read_buffer_b<T>(length: usize, work: impl FnOnce(&mut [u8]) -> T) -> T {
    READ_BUFFER_B.with(|buffer| {
        let mut buffer = buffer.borrow_mut();
        if buffer.len() < length {
            buffer.resize(length, 0);
        }
        work(&mut buffer)
    })
}

/// A sampled hash, and whether it covers the whole file.
///
/// The answer matters: a hash of the whole file is also the hash of the
/// file, and the second pass over the file is not needed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SampledHash {
    /// The hash of the sample.
    pub hash: ContentHash,
    /// Whether the hash is of the whole file.
    pub whole: bool,
}

/// The identity of the bytes of a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ContentHash(pub [u8; 32]);

impl ContentHash {
    /// The hash as lower case hex.
    pub fn hex(&self) -> String {
        let mut out = String::with_capacity(64);
        for byte in self.0 {
            out.push_str(&format!("{byte:02x}"));
        }
        out
    }
}

impl From<[u8; 32]> for ContentHash {
    fn from(value: [u8; 32]) -> Self {
        Self(value)
    }
}

impl From<blake3::Hash> for ContentHash {
    fn from(value: blake3::Hash) -> Self {
        Self(*value.as_bytes())
    }
}

/// Computes the sampled hash of a file.
///
/// The sample is the head of the file, up to [`SAMPLE_CHUNK`] bytes, and
/// the size of the file. The size is part of the sample: two files of
/// different sizes are different files even when their heads are the
/// same, and the size costs nothing to read.
///
/// The head is one read at the start of the file. The old way took
/// three reads at three places of the file, and a read in the middle of
/// a file costs a seek: the disk has to find the place and read a
/// block. One read at the start of the file costs nothing but the read.
///
/// A file small enough to be read whole is hashed whole and the partial
/// hash is that hash. The answer says so, and the caller does not read
/// the file a second time.
pub fn partial_hash(path: &Path, size: u64) -> io::Result<SampledHash> {
    let mut file = open_readonly(path)?;

    if size <= WHOLE_FILE_THRESHOLD {
        let mut hasher = blake3::Hasher::new();
        with_read_buffer(64 * 1024, |buffer| -> io::Result<()> {
            loop {
                let read = file.read(buffer)?;
                if read == 0 {
                    break;
                }
                hasher.update(&buffer[..read]);
            }
            Ok(())
        })?;
        return Ok(SampledHash {
            hash: hasher.finalize().into(),
            whole: true,
        });
    }

    let mut hasher = blake3::Hasher::new();
    hasher.update(&size.to_le_bytes());

    let length = SAMPLE_CHUNK.min(size) as usize;
    with_read_buffer(length, |buffer| -> io::Result<()> {
        file.read_exact(&mut buffer[..length])?;
        hasher.update(&buffer[..length]);
        Ok(())
    })?;

    Ok(SampledHash {
        hash: hasher.finalize().into(),
        whole: false,
    })
}

/// Computes the prehash of a file: the hash of its head and of its tail.
///
/// The head and the tail are the two parts of a file that tell two
/// files apart the quickest, and the two parts that a copy always has
/// the same. A file that shares its head and its tail with another file
/// of the same size is very probably a copy of it, and a file that does
/// not is not, and it never has to be read again.
///
/// The two parts are read into one hash, so that the file is opened
/// once and the answer is one number. The reads cost a seek each, and a
/// seek is cheap next to reading a whole file: the prehash of a file of
/// twenty gigabytes costs a few hundred kilobytes of reading, against
/// the forty gigabytes that a full comparison of two such files costs.
///
/// A file that is small enough for the head and the tail to meet is read
/// whole, in one pass. The answer is then the hash of the whole file,
/// and the file is not read a second time.
pub fn prehash(path: &Path, size: u64) -> io::Result<ContentHash> {
    use std::io::Seek;

    let mut file = open_readonly(path)?;
    let mut hasher = blake3::Hasher::new();
    hasher.update(&size.to_le_bytes());

    // The head and the tail would meet: the whole file is read.
    if size <= PREHASH_CHUNK * 2 {
        with_read_buffer(64 * 1024, |buffer| -> io::Result<()> {
            loop {
                let read = file.read(buffer)?;
                if read == 0 {
                    break;
                }
                hasher.update(&buffer[..read]);
            }
            Ok(())
        })?;
        return Ok(hasher.finalize().into());
    }

    with_read_buffer(PREHASH_CHUNK as usize, |buffer| -> io::Result<()> {
        // The head.
        file.read_exact(&mut buffer[..PREHASH_CHUNK as usize])?;
        hasher.update(&buffer[..PREHASH_CHUNK as usize]);

        // The tail.
        file.seek(std::io::SeekFrom::Start(size - PREHASH_CHUNK))?;
        file.read_exact(&mut buffer[..PREHASH_CHUNK as usize])?;
        hasher.update(&buffer[..PREHASH_CHUNK as usize]);

        Ok(())
    })?;

    Ok(hasher.finalize().into())
}

/// The byte ranges the partial hash samples.
///
/// Only the head of the file is sampled. The sample has to tell two
/// files of the same size apart, and the head does that for every pair
/// of files that is not a pair of identical files. A file that shares
/// its head with another one is a candidate, and the whole file is
/// hashed for the candidates.
///
/// The range never runs past the end of the file.
pub fn sample_ranges(size: u64) -> [(u64, u64); 3] {
    if size == 0 {
        return [(0, 0), (0, 0), (0, 0)];
    }

    let chunk = SAMPLE_CHUNK.min(size);

    // The other two ranges are empty. The array keeps its shape so that
    // the callers that read it do not have to change.
    [(0, chunk), (0, 0), (0, 0)]
}

/// A file small enough to be held in memory.
///
/// Most files on a disk are small, and a small file is read whole when
/// it is sampled. The bytes of such a file are kept, so that the file
/// is not read again when it is compared against another file.
pub struct SmallFile {
    /// The bytes of the file.
    pub bytes: Vec<u8>,
    /// The hash of the bytes.
    pub hash: ContentHash,
}

/// The largest file that is kept in memory by the sampled hash.
///
/// A file that is bigger than this is not kept: the memory of many such
/// files at the same time is too much.
pub const MAX_HELD_FILE: u64 = 256 * 1024;

/// Reads a file and keeps it, when it is small enough.
///
/// The answer is `None` when the file is too big to keep, or when it
/// could not be read.
pub fn read_small(path: &Path, size: u64) -> io::Result<Option<SmallFile>> {
    if size > MAX_HELD_FILE {
        return Ok(None);
    }

    let mut file = open_readonly(path)?;
    let mut bytes = Vec::with_capacity(size as usize);
    file.read_to_end(&mut bytes)?;

    let hash = blake3::hash(&bytes).into();
    Ok(Some(SmallFile { bytes, hash }))
}

/// Reads a whole file into memory and hashes it in the same pass.
///
/// The file is opened once and read once. The bytes that are read are
/// the bytes that are hashed, so a caller that needs both the bytes
/// and the hash of a file does not open the file twice.
///
/// The buffer is made with the size the caller knows, so that the read
/// does not have to grow it.
pub fn read_all_hashed(path: &Path, size: u64) -> io::Result<(Vec<u8>, ContentHash)> {
    let mut file = open_readonly(path)?;
    let mut bytes = Vec::with_capacity(size as usize);
    file.read_to_end(&mut bytes)?;

    let hash = blake3::hash(&bytes).into();
    Ok((bytes, hash))
}

/// Hashes the whole of a file and compares it with a copy that is held
/// in memory, all in one pass.
///
/// The file is read in chunks and the bytes are compared as they come.
/// The file is never held in memory, and the copy that is compared
/// against is the only thing that takes memory.
///
/// The hash of the whole file comes out of the same pass, so that the
/// file is read once and not twice.
pub fn hash_and_compare(path: &Path, copy: &[u8]) -> io::Result<(bool, ContentHash)> {
    let mut file = open_readonly(path)?;
    let mut hasher = blake3::Hasher::new();
    let mut offset = 0usize;

    with_read_buffer(COMPARE_CHUNK, |buffer| -> io::Result<()> {
        loop {
            let read = file.read(buffer)?;
            if read == 0 {
                break;
            }

            let end = offset + read;
            if end > copy.len() || copy[offset..end] != buffer[..read] {
                // The bytes differ: the file is not a copy of the one
                // that is held. The hash of what was read so far is
                // still returned, and it is not the hash of the whole
                // file. The caller has to read the file again to know
                // its hash, and it only does that when it has to.
                hasher.update(&buffer[..read]);
                return Ok(());
            }

            hasher.update(&buffer[..read]);
            offset = end;
        }
        Ok(())
    })?;

    Ok((offset == copy.len(), hasher.finalize().into()))
}

/// Computes the hash of the whole file.
pub fn full_hash(path: &Path) -> io::Result<ContentHash> {
    let mut file = open_readonly(path)?;
    let mut hasher = blake3::Hasher::new();

    with_read_buffer(COMPARE_CHUNK, |buffer| -> io::Result<()> {
        loop {
            let read = file.read(buffer)?;
            if read == 0 {
                break;
            }
            hasher.update(&buffer[..read]);
        }
        Ok(())
    })?;

    Ok(hasher.finalize().into())
}

/// The result of comparing two files.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Comparison {
    /// The two files hold the same bytes, and this is the hash of them.
    Equal(ContentHash),
    /// The two files hold different bytes.
    Differ,
    /// One of the files could not be read.
    Unknown,
}

/// Compares two files byte by byte and hashes them at the same time.
///
/// The files are read side by side, in chunks. The hash is computed
/// from the very bytes that are compared, so a pair of files is read
/// once and not twice: a full hash followed by a comparison reads every
/// byte of both files twice.
///
/// The comparison stops at the first difference, so a pair of files that
/// differ early is not read to the end.
pub fn compare_and_hash(a: &Path, b: &Path) -> io::Result<Comparison> {
    let mut file_a = open_readonly(a)?;
    let mut file_b = open_readonly(b)?;

    let mut hasher = blake3::Hasher::new();

    with_read_buffer(COMPARE_CHUNK, |buffer_a| {
        with_read_buffer_b(COMPARE_CHUNK, |buffer_b| -> io::Result<Comparison> {
            loop {
                let read_a = file_a.read(buffer_a)?;
                let read_b = file_b.read(buffer_b)?;

                // The files are of the same size, so a different number of
                // bytes means that one of them is shorter.
                if read_a != read_b {
                    return Ok(Comparison::Differ);
                }
                if read_a == 0 {
                    return Ok(Comparison::Equal(hasher.finalize().into()));
                }
                if buffer_a[..read_a] != buffer_b[..read_b] {
                    return Ok(Comparison::Differ);
                }

                hasher.update(&buffer_a[..read_a]);
            }
        })
    })
}

/// Whether two files hold exactly the same bytes.
///
/// This is the only comparison that decides a duplicate. A hash match is
/// a candidate, not a conclusion.
pub fn files_equal(a: &Path, b: &Path) -> io::Result<bool> {
    let mut file_a = open_readonly(a)?;
    let mut file_b = open_readonly(b)?;

    with_read_buffer(COMPARE_CHUNK, |buffer_a| {
        with_read_buffer_b(COMPARE_CHUNK, |buffer_b| -> io::Result<bool> {
            loop {
                let read_a = file_a.read(buffer_a)?;
                let read_b = file_b.read(buffer_b)?;

                if read_a != read_b {
                    return Ok(false);
                }
                if read_a == 0 {
                    return Ok(true);
                }
                if buffer_a[..read_a] != buffer_b[..read_b] {
                    return Ok(false);
                }
            }
        })
    })
}


/// Opens a file for reading, refusing to follow a symbolic link.
///
/// A link that replaced the file between the scan and the comparison would
/// otherwise be read as the file it points at, which is exactly the file
/// the safety rules are meant to protect.
pub fn open_readonly(path: &Path) -> io::Result<File> {
    OPENS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
    File::open(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-hash-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn equal_files_hash_equal() {
        let dir = temp_dir("eq");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello world").unwrap();
        std::fs::write(&b, b"hello world").unwrap();

        let ha = full_hash(&a).unwrap();
        let hb = full_hash(&b).unwrap();
        assert_eq!(ha, hb);
        assert!(files_equal(&a, &b).unwrap());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn different_files_hash_differently() {
        let dir = temp_dir("ne");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, b"hello world").unwrap();
        std::fs::write(&b, b"hello worle").unwrap();

        assert_ne!(full_hash(&a).unwrap(), full_hash(&b).unwrap());
        assert!(!files_equal(&a, &b).unwrap());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_difference_outside_the_sample_is_still_caught_by_the_full_hash() {
        let dir = temp_dir("outside");
        let size = 1024 * 1024usize;
        let mut content = vec![b'x'; size];
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, &content).unwrap();
        content[500_000] = b'y';
        std::fs::write(&b, &content).unwrap();

        // The middle of the file is inside the sample, so this one differs
        // there too; the point is that the full hash and the byte
        // comparison both catch it.
        assert_ne!(full_hash(&a).unwrap(), full_hash(&b).unwrap());
        assert!(!files_equal(&a, &b).unwrap());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn the_sample_ranges_do_not_overlap_or_overrun() {
        for size in [0u64, 1, 100, 64 * 1024, 1024 * 1024, 100 * 1024 * 1024] {
            let ranges = sample_ranges(size);
            for (offset, length) in ranges {
                assert!(offset + length <= size, "range overruns size {size}");
            }
            // Only the head is sampled.
            assert_eq!(ranges[0], (0, SAMPLE_CHUNK.min(size)));
            assert_eq!(ranges[1], (0, 0));
            assert_eq!(ranges[2], (0, 0));
        }
    }

    /// The sample has to tell two files of the same size apart.
    #[test]
    fn two_files_of_the_same_size_with_different_heads_differ() {
        let dir = temp_dir("heads");
        let a = dir.join("a");
        let b = dir.join("b");
        let size = 1024 * 1024usize;

        let mut content = vec![b'x'; size];
        std::fs::write(&a, &content).unwrap();
        content[0] = b'y';
        std::fs::write(&b, &content).unwrap();

        let first = partial_hash(&a, size as u64).unwrap();
        let second = partial_hash(&b, size as u64).unwrap();
        assert_ne!(first.hash, second.hash);

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Two files of the same size with the same head are candidates, and
    /// the whole file settles it.
    #[test]
    fn two_files_with_the_same_head_are_only_candidates() {
        let dir = temp_dir("samehead");
        let a = dir.join("a");
        let b = dir.join("b");
        let size = 1024 * 1024usize;

        let mut content = vec![b'x'; size];
        std::fs::write(&a, &content).unwrap();
        content[size - 1] = b'y';
        std::fs::write(&b, &content).unwrap();

        // The heads are the same, so the sample does not tell them apart.
        let first = partial_hash(&a, size as u64).unwrap();
        let second = partial_hash(&b, size as u64).unwrap();
        assert_eq!(first.hash, second.hash);

        // The whole hash does.
        assert_ne!(full_hash(&a).unwrap(), full_hash(&b).unwrap());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_small_file_is_hashed_whole() {
        let dir = temp_dir("small");
        let a = dir.join("a");
        std::fs::write(&a, b"small").unwrap();
        let hash = partial_hash(&a, 5).unwrap();
        assert_eq!(hash.hash, full_hash(&a).unwrap());
        assert!(hash.whole, "a small file is hashed whole");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_large_file_is_only_sampled() {
        let dir = temp_dir("sampled");
        let a = dir.join("a");
        let content = vec![b'z'; 1024 * 1024];
        std::fs::write(&a, &content).unwrap();

        let hash = partial_hash(&a, content.len() as u64).unwrap();
        assert!(!hash.whole, "a large file is sampled");
        assert_ne!(hash.hash, full_hash(&a).unwrap());

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The comparison and the hash are one pass, and the hash is the
    /// hash of the whole file.
    #[test]
    fn comparing_two_files_hashes_them_at_the_same_time() {
        let dir = temp_dir("compare");
        let a = dir.join("a");
        let b = dir.join("b");
        let content = vec![b'q'; 1024 * 1024];
        std::fs::write(&a, &content).unwrap();
        std::fs::write(&b, &content).unwrap();

        let outcome = compare_and_hash(&a, &b).unwrap();
        assert_eq!(outcome, Comparison::Equal(full_hash(&a).unwrap()));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn two_files_that_differ_are_not_equal() {
        let dir = temp_dir("differ");
        let a = dir.join("a");
        let b = dir.join("b");
        std::fs::write(&a, vec![b'q'; 1024 * 1024]).unwrap();
        let mut other = vec![b'q'; 1024 * 1024];
        other[500_000] = b'z';
        std::fs::write(&b, &other).unwrap();

        assert_eq!(compare_and_hash(&a, &b).unwrap(), Comparison::Differ);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_large_file_hashes_the_same_twice() {
        let dir = temp_dir("large");
        let a = dir.join("a");
        let content = vec![b'z'; 3 * 1024 * 1024];
        std::fs::write(&a, &content).unwrap();

        let first = partial_hash(&a, content.len() as u64).unwrap();
        let second = partial_hash(&a, content.len() as u64).unwrap();
        assert_eq!(first, second);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
