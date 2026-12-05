//! The duplicate detection pipeline.
//!
//! Six stages, each of which is allowed to throw files away and none of
//! which is allowed to add them:
//!
//! 1. Group by logical size. Files of different sizes cannot be equal.
//! 2. Collapse hard links. Two names for one inode are one file, not a
//!    duplicate pair, and they do not waste space twice.
//! 3. Hash a sample of each file. Files that differ there are different.
//! 4. Hash each file whole. Files that differ there are different.
//! 5. Compare the bytes. Only files that are byte-for-byte equal are
//!    duplicates.
//! 6. Compare the metadata that matters. Two files with the same content
//!    but different resource forks are not interchangeable.
//!
//! The order matters: the cheap tests come first, so the expensive ones
//! run on as few files as possible.
//!
//! Every hashing stage runs in parallel, but the parallelism is bounded
//! per volume: a mechanical disk read by sixteen threads at once is
//! slower than one read at a time, not sixteen times faster.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use rayon::prelude::*;

use serde::{Deserialize, Serialize};

use crate::hashing::{self, ContentHash};
use crate::metadata::{FileId, FileMeta, MetadataFingerprint};
use crate::scheduler::IoLimiter;

/// The verification state of a file in a duplicate group.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Verification {
    /// The bytes were compared and are equal.
    Verified,
    /// The bytes have not been compared yet.
    Pending,
    /// The file changed while it was being read.
    Unstable,
    /// The volume went away.
    Offline,
    /// The file could not be read.
    Unreadable,
    /// The metadata could not be compared.
    MetadataUnknown,
}

/// How a scan decides that two files are the same.
///
/// The two ways answer the same question, and they answer it with a
/// different amount of work and with a different amount of certainty.
///
/// A quick scan does not read the files at all. It puts two files
/// together when they have the same name and the same size, and it
/// leaves the judgement to the user: the list shows the files, the
/// user knows whether the two videos are the same video, and the user
/// says which to keep. The cost is nothing but the walk of the disk.
///
/// A precise scan reads the files and compares their bytes. The answer
/// is certain, and the cost is the whole of the data that is involved.
///
/// The quick way is the default, because the question the user has is
/// not "prove that these are the same" but "show me the ones that look
/// the same". A file that was copied and then renamed is caught by the
/// quick way, and a file that was edited after it was copied is caught
/// by the precise one.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, Default)]
pub enum MatchMode {
    /// The files are put together by their name and their size.
    ///
    /// Nothing is read. The user judges the list.
    #[default]
    Quick,
    /// The files are put together by their content.
    ///
    /// Every candidate is read, and the bytes are compared.
    Precise,
    /// The files are put together by the sample of their content.
    ///
    /// The head and the tail of the file are read, and the files whose
    /// samples are the same are put together. A file that was renamed
    /// after it was copied is found by this way, and the way it is
    /// found in is much cheaper than reading the whole of every file:
    /// only the head and the tail of a file are read, and only the
    /// files that share their sample with another file are read whole.
    Sampled,
}

/// The name that a file is matched by, without the marks that a copy
/// leaves on it.
///
/// A file that was copied leaves a mark on the name of the copy: the
/// Finder writes `movie (1)`, and people write `movie copy` and
/// `movie_final`. Two files whose names are the same once those marks
/// are taken off are the same file to a person, and the quick way has
/// to see them together.
pub fn match_name(path: &std::path::Path) -> Vec<u8> {
    let name = path.file_name().unwrap_or_default().as_encoded_bytes();

    // The stem and the extension. The extension is kept, because two
    // files of the same name and the same size but of a different kind
    // are not the same file.
    let (stem, extension) = match name.iter().rposition(|byte| *byte == b'.') {
        Some(dot) if dot > 0 => (&name[..dot], &name[dot..]),
        _ => (name, &name[name.len()..]),
    };

    // The marks of a copy, longest first so that " - copy" is taken off
    // before " copy" is.
    const MARKS: [&[u8]; 11] = [
        b" - copy",
        b" - Copy",
        b" copy",
        b" Copy",
        b"_copy",
        b"-copy",
        b".copy",
        b" (1)",
        b"(1)",
        b" (2)",
        b" backup",
    ];

    let mut end = stem.len();
    'outer: loop {
        for mark in MARKS {
            if end >= mark.len() && stem[end - mark.len()..end].eq_ignore_ascii_case(mark) {
                end -= mark.len();
                continue 'outer;
            }
        }
        break;
    }

    // The space that is left before the mark is taken off as well, so
    // that "movie copy" and "moviecopy" are the same name.
    while end > 0 && (stem[end - 1] == b' ' || stem[end - 1] == b'_' || stem[end - 1] == b'-') {
        end -= 1;
    }

    let mut matched = Vec::with_capacity(end + extension.len());
    matched.extend_from_slice(&stem[..end]);
    matched.extend_from_slice(extension);
    matched
}

/// How a group's files relate to each other.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum GroupKind {
    /// Every file in the group has identical content and identical
    /// metadata.
    Identical,
    /// The files have identical content but different metadata.
    MetadataDiffers,
}

/// A file in a duplicate group.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct GroupMember {
    /// The path of the file.
    pub path: PathBuf,
    /// The metadata captured during the scan.
    pub meta: FileMeta,
    /// The volume the file lives on.
    pub volume: u32,
    /// The verification state.
    pub verification: Verification,
    /// Whether this file is a hard link of another member.
    pub hard_link: bool,
    /// Whether this file has the same metadata as the first member of
    /// its group.
    ///
    /// The metadata is the permissions, the owner and the extended
    /// attributes of the file. Two copies of the same file usually have
    /// the same metadata, and the ones that do not are the ones that
    /// were made by a program that wrote the file again.
    ///
    /// The fingerprint itself is not kept. It holds the extended
    /// attributes of the file, and it was the largest thing in the
    /// memory of a scan, and nobody looks at it.
    pub same_metadata: bool,
}

/// A set of files with identical content.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DuplicateGroup {
    /// The id of the group, stable for the lifetime of a result set.
    pub id: u64,
    /// The files in the group.
    pub members: Vec<GroupMember>,
    /// The logical size of one copy.
    pub size: u64,
    /// The hash of the content.
    pub hash: ContentHash,
    /// How the group's files relate to each other.
    pub kind: GroupKind,
    /// The member the app suggests as the keeper, if any.
    pub suggested_keeper: Option<usize>,
}

impl DuplicateGroup {
    /// The number of independent copies, hard links excluded.
    pub fn independent_copies(&self) -> usize {
        let mut seen = std::collections::HashSet::new();
        self.members
            .iter()
            .filter(|member| seen.insert(member.meta.id()))
            .count()
    }

    /// The logical size of the data that is duplicated.
    ///
    /// One copy is kept, so the duplicated data is the size of the group
    /// minus one copy.
    pub fn duplicate_data(&self) -> u64 {
        let copies = self.independent_copies();
        if copies <= 1 {
            0
        } else {
            self.size * (copies as u64 - 1)
        }
    }
}

/// The counts of each stage, for the progress display and the benchmark.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PipelineStats {
    /// The number of files that entered the pipeline.
    pub input: u64,
    /// The number of files left after the size grouping.
    pub after_size: u64,
    /// The number of files left after the hard link collapsing.
    pub after_identity: u64,
    /// The number of files left after the sampled hash.
    pub after_partial: u64,
    /// The number of files left after the full hash.
    pub after_full: u64,
    /// The number of files left after the byte comparison.
    pub after_compare: u64,
    /// The bytes read by the sampled hashing.
    pub partial_bytes: u64,
    /// The bytes read by the full hashing.
    pub full_bytes: u64,
    /// The bytes read by the byte comparison.
    pub compare_bytes: u64,
}

/// The result of a pipeline run.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PipelineResult {
    /// The duplicate groups.
    pub groups: Vec<DuplicateGroup>,
    /// The counts of each stage.
    pub stats: PipelineStats,
    /// The files whose content could not be verified.
    pub unresolved: Vec<UnresolvedFile>,
}

/// A file that could not be resolved into a group.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct UnresolvedFile {
    /// The path of the file.
    pub path: PathBuf,
    /// Why it could not be resolved.
    pub verification: Verification,
}

/// Runs the duplicate detection pipeline over a set of scanned files.
///
/// The mode decides how much of the content is read. A full run reads
/// every candidate whole and compares the bytes, and the answer is
/// certain. A fast run reads a sample of every candidate, and the
/// answer is a suspicion: the files are confirmed when they are about
/// to be removed, so that nothing is removed on the strength of a
/// sample.
pub fn detect(
    records: &[crate::scanner::FileRecord],
    limiter: &IoLimiter,
    cancel: Arc<AtomicBool>,
) -> PipelineResult {
    detect_with(records, limiter, cancel, MatchMode::Precise)
}

/// Runs the duplicate detection pipeline in the given mode.
pub fn detect_with(
    records: &[crate::scanner::FileRecord],
    limiter: &IoLimiter,
    cancel: Arc<AtomicBool>,
    mode: MatchMode,
) -> PipelineResult {
    let mut groups: Vec<DuplicateGroup> = Vec::new();

    let stats = detect_with_sink(records, limiter, cancel, mode, &mut |group| {
        groups.push(group)
    });

    // The groups are put in the order the user expects: the ones that
    // free the most space come first.
    groups.sort_by(|a, b| {
        b.duplicate_data()
            .cmp(&a.duplicate_data())
            .then_with(|| a.members[0].path.cmp(&b.members[0].path))
    });

    PipelineResult {
        groups,
        stats,
        unresolved: Vec::new(),
    }
}

/// Runs the duplicate detection pipeline, and hands the groups over as
/// they are found.
///
/// The sink is called once for every group, and the pipeline does not
/// keep the group after the call. A scan of a whole drive finds
/// hundreds of thousands of groups, and holding all of them in the
/// memory of the process costs more than the walk of the disk did.
///
/// The groups are in the order they were found, and not in the order
/// the user sees them: the order the user sees is the order of the
/// query that reads them.
pub fn detect_with_sink(
    records: &[crate::scanner::FileRecord],
    limiter: &IoLimiter,
    cancel: Arc<AtomicBool>,
    mode: MatchMode,
    sink: &mut dyn FnMut(DuplicateGroup),
) -> PipelineStats {
    let mut stats = PipelineStats {
        input: records.len() as u64,
        ..Default::default()
    };

    // Stage 1: group by size. A file of zero bytes is not a duplicate of
    // anything worth cleaning, so empty files are dropped here rather than
    // filling a group with every empty file on the disk.
    let mut by_size: HashMap<u64, Vec<usize>> = HashMap::new();
    for (index, record) in records.iter().enumerate() {
        if record.meta.size == 0 {
            continue;
        }
        by_size.entry(record.meta.size).or_default().push(index);
    }

    let mut size_groups: Vec<Vec<usize>> = by_size
        .into_values()
        .filter(|members| members.len() >= 2)
        .collect();
    for group in &mut size_groups {
        group.sort_unstable();
    }
    stats.after_size = size_groups.iter().map(|group| group.len() as u64).sum();

    // The files are put together by their name and their size. The name
    // is the name without the marks that a copy leaves on it, so that a
    // file and the copy of it are put together.
    //
    // Only the files that share a size are candidates. A file whose size
    // is alone on the disk can never be a duplicate.
    //
    // The candidates are put in a flat list that is sorted, and not in a
    // map of vectors. The list is three words per file, and a map of
    // vectors is a vector and a hash entry per file: the list is the
    // smaller of the two by a wide margin, and the sort is cheap next
    // to the walk of the disk.
    let mut candidates: Vec<([u8; 16], u64, u32)> = Vec::with_capacity(
        size_groups.iter().map(|group| group.len()).sum(),
    );
    for group in &size_groups {
        for &index in group {
            candidates.push((
                match_name_hash(&records[index].path),
                records[index].meta.size,
                index as u32,
            ));
        }
    }
    candidates.sort_unstable();

    // Stage 2: collapse hard links. Two paths for one inode are one file:
    // they hold the same bytes and they waste the space once. Only one of
    // them is read, and the other is carried along so the group can show
    // that both names point at one file.
    //
    // The collapse is done inside a size group. Two names of one inode
    // are of the same size, so a file and its other name are always in
    // the same group.
    let mut hard_linked = vec![false; records.len()];
    let mut aliases: HashMap<usize, Vec<usize>> = HashMap::new();
    let mut collapsed: Vec<Vec<usize>> = Vec::with_capacity(size_groups.len());
    for group in size_groups {
        let mut seen: HashMap<FileId, usize> = HashMap::new();
        let mut kept: Vec<usize> = Vec::with_capacity(group.len());
        for index in group {
            let id = records[index].meta.id();
            match seen.get(&id) {
                Some(&first) => {
                    hard_linked[index] = true;
                    aliases.entry(first).or_default().push(index);
                }
                None => {
                    seen.insert(id, index);
                    kept.push(index);
                }
            }
        }
        collapsed.push(kept);
    }
    stats.after_identity = collapsed.iter().map(|group| group.len() as u64).sum();

    // The quick way stops here. The files are put together by their name
    // and their size, and nothing is read. The user judges the list.
    if mode == MatchMode::Quick {
        return quick_groups(records, &candidates, &hard_linked, &aliases, stats, sink);
    }

    // The sampled way stops here as well, but it reads a little of every
    // file. The name plays no part in it: a file that was renamed after
    // it was copied is found by this way and not by the quick one.
    if mode == MatchMode::Sampled {
        return sampled_groups(
            records,
            &collapsed,
            &hard_linked,
            &aliases,
            limiter,
            &cancel,
            stats,
            sink,
        );
    }

    // Stage 3, 4 and 5: the content.
    //
    // The small files and the large files take different paths, because
    // the cost of reading them is different.
    //
    // A small file is read once. The bytes that are read are the bytes
    // that are hashed, and they are compared against the bytes of the
    // representative of the group in the same pass. The pipeline used to
    // hash a file in one stage and read it again in the next to compare
    // it, and a scan of a hundred thousand small files opened every one
    // of them twice.
    //
    // A large file is sampled first: the head of the file is read, and a
    // file whose head differs from the head of the representative is
    // thrown away without the rest of it ever being read. The files that
    // survive are read whole and compared in the same pass.

    let mut small_groups: Vec<Vec<usize>> = Vec::new();
    let mut large_groups: Vec<Vec<usize>> = Vec::new();
    for group in collapsed {
        if group.len() < 2 {
            continue;
        }
        if records[group[0]].meta.size <= hashing::WHOLE_FILE_THRESHOLD {
            small_groups.push(group);
        } else {
            large_groups.push(group);
        }
    }

    let small_outcomes: Vec<VerifyOutcome> = small_groups
        .par_iter()
        .map(|group| verify_small_group(group, records, limiter, &cancel))
        .collect();

    // The large files are sampled. The sample holds the size of the
    // file, so two files of a different size never share a sample and
    // the groups of the sample are the groups of a size.
    //
    // Only the files whose sample is the same as the sample of another
    // file are read whole. The sample of two files that differ cannot
    // be the same, and the whole hash of such a pair is a waste of the
    // reading: the sample of the head and the tail of a file tells
    // almost everything about it.
    let large_members: Vec<usize> = large_groups.iter().flatten().copied().collect();
    let samples: Vec<(usize, ContentHash)> = large_members
        .par_iter()
        .filter(|_| !cancel.load(Ordering::Relaxed))
        .filter_map(|index| {
            let _permit = limiter.acquire(records[*index].volume);
            hashing::prehash(&records[*index].path, records[*index].meta.size)
                .ok()
                .map(|hash| (*index, hash))
        })
        .collect();


    // The files that share their sample with another file.
    let mut by_sample: HashMap<ContentHash, Vec<usize>> = HashMap::new();
    for (index, hash) in &samples {
        by_sample.entry(*hash).or_default().push(*index);
    }
    let candidates: Vec<usize> = by_sample
        .into_values()
        .filter(|members| members.len() >= 2)
        .flatten()
        .collect();

    // The large files are hashed whole. The hash of the whole file is
    // read out of the bytes of the file, and two files whose hash is
    // the same are the same file, so the hash is the comparison.
    //
    // The files used to be compared byte against byte, with the bytes
    // of one of them held in memory: a group of twenty gigabytes held
    // twenty gigabytes, and the memory of the app went up with the size
    // of the disk. The files are read one at a time now, and the
    // memory of the comparison is a buffer.
    let whole_hashes: Vec<(usize, ContentHash)> = candidates
        .par_iter()
        .filter(|_| !cancel.load(Ordering::Relaxed))
        .filter_map(|index| {
            let _permit = limiter.acquire(records[*index].volume);
            hashing::full_hash(&records[*index].path)
                .ok()
                .map(|hash| (*index, hash))
        })
        .collect();

    let mut by_whole: HashMap<ContentHash, Vec<usize>> = HashMap::new();
    for (index, hash) in &whole_hashes {
        by_whole.entry(*hash).or_default().push(*index);
    }
    let whole_groups: Vec<Vec<usize>> = by_whole
        .into_values()
        .filter(|members| members.len() >= 2)
        .collect();

    let mut outcomes = small_outcomes;

    // The hash of a group is the hash of its first member.
    let hash_of: HashMap<usize, ContentHash> = whole_hashes.into_iter().collect();
    for members in &whole_groups {
        let Some(hash) = hash_of.get(&members[0]) else {
            continue;
        };
        let mut all = Vec::with_capacity(members.len());
        all.extend(members.iter().copied());
        let count = all.len() as u64;
        stats.full_bytes += records[members[0]].meta.size * count;
        outcomes.push(VerifyOutcome {
            groups: vec![VerifiedGroup { hash: *hash, members: all }],
            after_partial: count,
            partial_bytes: 0,
            compared_bytes: 0,
            full_bytes: 0,
        });
    }

    let mut all_groups: Vec<(ContentHash, Vec<usize>)> = Vec::new();
    for outcome in outcomes {
        stats.after_partial += outcome.after_partial;
        stats.partial_bytes += outcome.partial_bytes;
        stats.compare_bytes += outcome.compared_bytes;
        stats.full_bytes += outcome.full_bytes;
        for group in outcome.groups {
            all_groups.push((group.hash, group.members));
        }
    }
    let after_full = all_groups
        .iter()
        .flat_map(|(_, members)| members.iter().copied())
        .count() as u64;
    stats.after_full = after_full;

    // Stage 6: the metadata comparison.
    //
    // The fingerprints of every member of every group are read in one
    // pass. The groups used to be built one at a time, and every group
    // started a parallel pass of its own: a scan that found forty
    // thousand groups started forty thousand parallel passes, and the
    // scheduling cost of those was larger than the reading of the
    // fingerprints.
    let mut wanted: Vec<usize> = Vec::new();
    for (_, members) in &all_groups {
        for &index in members {
            wanted.push(index);
            // The other names of a file are carried into the group, so
            // that the list shows that two entries are one file.
            if let Some(extra) = aliases.get(&index) {
                wanted.extend(extra.iter().copied());
            }
        }
    }
    wanted.sort_unstable();
    wanted.dedup();

    // The fingerprints are read side by side. They are read from the
    // disk, and one member after the other leaves the disk idle while
    // the next file is being opened.
    //
    // The fingerprint of a member is compared with the fingerprint of
    // the first member of its group, and only the answer is kept: one
    // word per member.
    //
    // The fingerprint itself is not kept. It holds the extended
    // attributes of the file, and the map of them was the largest thing
    // in the memory of a scan: a scan of four hundred thousand files
    // spent eighty megabytes on it, and the eighty megabytes bought one
    // bit per file.
    let first_of_group: HashMap<usize, usize> = all_groups
        .iter()
        .filter_map(|(_, members)| members.first().map(|first| (*first, *first)))
        .collect();
    let reference: HashMap<usize, Option<MetadataFingerprint>> = first_of_group
        .par_iter()
        .map(|(index, _)| (*index, MetadataFingerprint::read(&records[*index].path)))
        .collect();

    let mut same_metadata = vec![false; records.len()];
    same_metadata
        .par_iter_mut()
        .enumerate()
        .for_each(|(index, slot)| {
            let Some(group_first) = first_of_group.get(&index) else {
                return;
            };
            let Some(reference) = reference.get(group_first) else {
                return;
            };
            *slot = match (reference, MetadataFingerprint::read(&records[index].path)) {
                (Some(reference), Some(fingerprint)) => fingerprint == *reference,
                _ => false,
            };
        });

    let mut next_id = 1u64;
    let mut members_seen = 0u64;
    for (hash, members) in all_groups {
        let group = build_group(
            next_id,
            &members,
            records,
            &hard_linked,
            &aliases,
            &same_metadata,
            Verification::Verified,
            hash,
        );
        next_id += 1;
        members_seen += group.members.len() as u64;

        // The group is handed over and is not kept. A scan of a whole
        // drive finds hundreds of thousands of groups, and holding all
        // of them in the memory of the process costs more than the walk
        // of the disk did.
        sink(group);
    }

    stats.after_compare = members_seen;

    stats
}

/// Puts the files together by their name and their size, and reads
/// nothing.
///
/// The groups are the ones a person would make by looking at the list:
/// the same name and the same size. The user looks at the group and
/// says which copy to keep.
///
/// Nothing is read, so the cost of the whole thing is the walk of the
/// disk that came before it.
fn quick_groups(
    records: &[crate::scanner::FileRecord],
    candidates: &[([u8; 16], u64, u32)],
    hard_linked: &[bool],
    aliases: &HashMap<usize, Vec<usize>>,
    mut stats: PipelineStats,
    sink: &mut dyn FnMut(DuplicateGroup),
) -> PipelineStats {
    let mut next_id = 1u64;

    // The list is sorted, so the files that go together are next to
    // each other, and the whole list is walked once.
    let mut start = 0usize;
    while start < candidates.len() {
        let key = (candidates[start].0, candidates[start].1);
        let mut end = start + 1;
        while end < candidates.len()
            && candidates[end].0 == key.0
            && candidates[end].1 == key.1
        {
            end += 1;
        }

        // The names of one file are one file, so they are collapsed
        // before the group is made.
        let mut seen: HashMap<FileId, usize> = HashMap::new();
        let mut kept: Vec<usize> = Vec::with_capacity(end - start);
        for entry in &candidates[start..end] {
            let index = entry.2 as usize;
            let id = records[index].meta.id();
            if seen.insert(id, index).is_none() {
                kept.push(index);
            }
        }
        start = end;

        if kept.len() < 2 {
            continue;
        }

        let group = build_group(
            next_id,
            &kept,
            records,
            hard_linked,
            aliases,
            &[],
            Verification::Pending,
            ContentHash([0u8; 32]),
        );
        next_id += 1;
        stats.after_partial += group.members.len() as u64;

        // The group is handed over and is not kept.
        sink(group);
    }

    stats.after_full = stats.after_partial;
    stats.after_compare = stats.after_partial;

    stats
}

/// Puts the files together by their content, and reads only a little of
/// every file.
///
/// The name plays no part here. Two files that hold the same bytes are
/// found whether they are called the same thing or not, and a file that
/// was renamed after it was copied is found with it.
///
/// The way it is found in is this:
///
/// 1. The files are put together by their size. A file whose size is
///    alone on the disk can never be a duplicate, and it is not read.
/// 2. The head and the tail of every file that is left are read, and
///    the hash of those is the sample of the file. A file of a
///    megabyte costs a few kilobytes of reading.
/// 3. The files that share their sample with another file are read
///    whole, and the hash of the whole file is the answer.
///
/// The third step is what keeps the answer certain. The sample alone is
/// a suspicion, and a file that is only a suspect is not a target: it
/// is confirmed before it is moved to the Trash, so that nothing is
/// removed on the strength of a sample.
///
/// The cost of this is the head and the tail of every file of a size
/// that is shared, and not the whole of every file on the disk.
fn sampled_groups(
    records: &[crate::scanner::FileRecord],
    size_groups: &[Vec<usize>],
    hard_linked: &[bool],
    aliases: &HashMap<usize, Vec<usize>>,
    limiter: &IoLimiter,
    cancel: &AtomicBool,
    mut stats: PipelineStats,
    sink: &mut dyn FnMut(DuplicateGroup),
) -> PipelineStats {
    let members: Vec<usize> = size_groups
        .iter()
        .filter(|group| group.len() >= 2)
        .flatten()
        .copied()
        .collect();

    stats.after_partial = members.len() as u64;

    // The samples are read side by side. One file after the other
    // leaves the disk idle while the next file is being opened.
    let samples: Vec<(usize, ContentHash)> = members
        .par_iter()
        .filter(|_| !cancel.load(Ordering::Relaxed))
        .filter_map(|index| {
            let _permit = limiter.acquire(records[*index].volume);
            hashing::prehash(&records[*index].path, records[*index].meta.size)
                .ok()
                .map(|hash| (*index, hash))
        })
        .collect();

    stats.partial_bytes = samples
        .iter()
        .map(|(index, _)| records[*index].meta.size.min(hashing::PREHASH_CHUNK as u64 * 2))
        .sum();

    // The files that share their sample with another file. A file whose
    // sample is alone is not read whole: the reading of the whole file
    // would be a waste, because there is nobody to compare it with.
    let mut by_sample: HashMap<ContentHash, Vec<usize>> = HashMap::new();
    for (index, hash) in &samples {
        by_sample.entry(*hash).or_default().push(*index);
    }

    let suspects: Vec<usize> = by_sample
        .into_values()
        .filter(|group| group.len() >= 2)
        .flatten()
        .collect();

    // The suspects are read whole, and the hash of the whole file is
    // the answer. The files are read one at a time, so that the memory
    // of the comparison is a buffer and not the size of the file.
    let whole: Vec<(usize, ContentHash)> = suspects
        .par_iter()
        .filter(|_| !cancel.load(Ordering::Relaxed))
        .filter_map(|index| {
            let _permit = limiter.acquire(records[*index].volume);
            hashing::full_hash(&records[*index].path)
                .ok()
                .map(|hash| (*index, hash))
        })
        .collect();

    stats.full_bytes = whole
        .iter()
        .map(|(index, _)| records[*index].meta.size)
        .sum();

    let mut by_whole: HashMap<ContentHash, Vec<usize>> = HashMap::new();
    for (index, hash) in &whole {
        by_whole.entry(*hash).or_default().push(*index);
    }

    let mut next_id = 1u64;

    for (hash, mut members) in by_whole {
        // The other names of a file are carried into the group, so that
        // the list shows that two entries are one file.
        let mut all = Vec::with_capacity(members.len());
        for &index in &members {
            all.push(index);
            if let Some(extra) = aliases.get(&index) {
                all.extend(extra.iter().copied());
            }
        }
        all.sort_unstable();
        all.dedup();

        if all.len() < 2 {
            continue;
        }

        // The members that hold the same file are collapsed, the same
        // way the quick way collapses them.
        let mut seen: HashMap<FileId, usize> = HashMap::new();
        let mut kept: Vec<usize> = Vec::with_capacity(all.len());
        for index in all {
            let id = records[index].meta.id();
            if seen.insert(id, index).is_none() {
                kept.push(index);
            }
        }
        members = kept;

        if members.len() < 2 {
            continue;
        }

        let group = build_group(
            next_id,
            &members,
            records,
            hard_linked,
            aliases,
            &[],
            Verification::Verified,
            hash,
        );
        next_id += 1;
        stats.after_full += group.members.len() as u64;

        // The group is handed over and is not kept.
        sink(group);
    }

    stats.after_compare = stats.after_full;

    stats
}
///
/// The name is hashed and the hash is the key of the map of the groups,
/// so that the map does not hold a copy of the name of every file on
/// the disk. The hash is sixteen bytes wide, and two names of the same
/// size that hash to the same value are one group of suspects: the
/// user looks at the group and tells them apart.
pub fn match_name_hash(path: &std::path::Path) -> [u8; 16] {
    let mut hasher = blake3::Hasher::new();
    hasher.update(&match_name(path));
    let digest = hasher.finalize();
    let mut out = [0u8; 16];
    out.copy_from_slice(&digest.as_bytes()[..16]);
    out
}

/// Whether a file has the same metadata as the first member of its
/// group.
///



/// A group that was verified.
#[derive(Debug)]
struct VerifiedGroup {
    /// The hash of the whole file of the group.
    hash: ContentHash,
    /// The members of the group.
    members: Vec<usize>,
}

/// The result of verifying a set of groups.
///
/// The counts are kept apart from the groups, so that the counts of
/// every group can be added up without walking the groups again.
#[derive(Debug, Default)]
struct VerifyOutcome {
    /// The groups that were found.
    groups: Vec<VerifiedGroup>,
    /// The number of files that were left after the sample.
    after_partial: u64,
    /// The bytes that the sample read.
    partial_bytes: u64,
    /// The bytes that were compared.
    compared_bytes: u64,
    /// The bytes that were hashed whole.
    full_bytes: u64,
}

/// Verifies a group of small files that are of the same size.
///
/// Every file is read once. The bytes that are read are the bytes that
/// are hashed, and they are compared against the bytes of the
/// representative of the group in the same pass.
///
/// The pipeline used to read a file in one stage to hash it and read it
/// again in the next to compare it. A scan of a hundred thousand small
/// files opened every one of them twice, and the opening is the most
/// expensive part of reading a small file.
fn verify_small_group(
    members: &[usize],
    records: &[crate::scanner::FileRecord],
    limiter: &IoLimiter,
    cancel: &AtomicBool,
) -> VerifyOutcome {
    let mut outcome = VerifyOutcome::default();
    let size = records[members[0]].meta.size;

    // The first member is read and kept. It is the representative of the
    // group, and every other member is compared against it.
    //
    // The copy of the representative is the only thing that is held in
    // memory. The other files are read in chunks and compared as they
    // come, so that a group of a thousand files costs the memory of one
    // file and not of a thousand. The pipeline used to read every file
    // of a group whole, and a scan of a small disk took three
    // gigabytes of memory for the sake of the comparison.
    let representative = members[0];
    let (rep_bytes, rep_hash) =
        match hashing::read_all_hashed(&records[representative].path, size) {
            Ok(read) => read,
            Err(_) => return outcome,
        };
    outcome.partial_bytes += size;

    let mut agree: Vec<usize> = Vec::new();
    // The files that differ from the representative. Their bytes are not
    // held: the hash is enough to find the files that are equal to each
    // other, and the bytes of a group of a thousand files would be a
    // thousand times the size of the group.
    let mut disagree: Vec<(usize, ContentHash)> = Vec::new();
    let mut hashes: Vec<ContentHash> = vec![rep_hash];

    // The files of the group are read side by side.
    //
    // They used to be read one after the other, and the group was one
    // piece of work for one thread: a group of two thousand files was
    // read by a single thread while the other threads sat idle. The
    // files of a group are now read by all the threads at once, and
    // the copy of the representative is shared by them.
    let results: Vec<(usize, ContentHash, bool)> = members[1..]
        .par_iter()
        .filter(|_| !cancel.load(Ordering::Relaxed))
        .filter_map(|index| {
            let _permit = limiter.acquire(records[*index].volume);
            hashing::hash_and_compare(&records[*index].path, &rep_bytes)
                .ok()
                .map(|(equal, hash)| (*index, hash, equal))
        })
        .collect();

    outcome.partial_bytes += size * (results.len() as u64 + 1);
    for (index, hash, equal) in results {
        hashes.push(hash);

        if equal {
            outcome.compared_bytes += size;
            agree.push(index);
        } else {
            disagree.push((index, hash));
        }
    }

    // The files that share a hash are the same file. The count is the
    // number of files that are still candidates after the sample.
    let mut counts: HashMap<ContentHash, usize> = HashMap::new();
    for hash in &hashes {
        *counts.entry(*hash).or_default() += 1;
    }
    outcome.after_partial = hashes.iter().filter(|hash| counts[hash] >= 2).count() as u64;

    if !agree.is_empty() {
        let mut all = Vec::with_capacity(agree.len() + 1);
        all.push(representative);
        all.extend(agree);
        outcome.groups.push(VerifiedGroup {
            hash: rep_hash,
            members: all,
        });
    }

    // The files that differ from the representative are compared with
    // each other: two files that both differ from it may still be equal
    // to each other.
    //
    // A head can only hold one group, and a group of a hundred files of
    // the same size holds a dozen groups of equal files: comparing
    // against one head finds one of them and loses the rest.
    if disagree.len() >= 2 {
        let mut by_hash: HashMap<ContentHash, Vec<usize>> = HashMap::new();
        for (index, hash) in &disagree {
            by_hash.entry(*hash).or_default().push(*index);
        }

        for (hash, indices) in by_hash {
            if indices.len() < 2 {
                continue;
            }

            // The files of a bucket share a hash of their whole content,
            // and a hash of the whole content is the answer. The bytes
            // are not compared again: they were read once, and the hash
            // came out of them.
            let mut all = Vec::with_capacity(indices.len());
            all.extend(indices);
            outcome.compared_bytes += size * all.len() as u64;
            outcome.groups.push(VerifiedGroup { hash, members: all });
        }
    }

    outcome
}


/// A copy of a file that is held in memory, and that gives its memory
/// back when it is dropped.


/// Builds a group from a set of verified members.
fn build_group(
    id: u64,
    members: &[usize],
    records: &[crate::scanner::FileRecord],
    hard_linked: &[bool],
    aliases: &HashMap<usize, Vec<usize>>,
    same_metadata: &[bool],
    verification: Verification,
    hash: ContentHash,
) -> DuplicateGroup {
    let mut group_members = Vec::with_capacity(members.len());

    for index in members {
        // The other names of this file are carried into the group, so the
        // list shows that two entries are one file.
        if let Some(extra) = aliases.get(index) {
            for alias in extra {
                let record = &records[*alias];
                group_members.push(GroupMember {
                    path: record.path.clone(),
                    meta: record.meta,
                    volume: record.volume,
                    verification,
                    hard_link: true,
                    same_metadata: same_metadata.get(*index).copied().unwrap_or(false),
                });
            }
        }

        let record = &records[*index];
        group_members.push(GroupMember {
            path: record.path.clone(),
            meta: record.meta,
            volume: record.volume,
            verification,
            hard_link: hard_linked[*index],
            same_metadata: same_metadata.get(*index).copied().unwrap_or(false),
        });
    }

    // The members are put in path order, so that the group is the same
    // every time it is read. The first member is the keeper when the
    // user has not chosen one, and a keeper that changes from run to
    // run is a keeper that cannot be trusted.
    group_members.sort_by(|a, b| a.path.cmp(&b.path));

    // Stage 6: the metadata comparison. The group's kind is decided by
    // whether every member has the same fingerprint as the first one.
    let kind = if group_members.iter().all(|member| member.same_metadata) {
        GroupKind::Identical
    } else {
        GroupKind::MetadataDiffers
    };

    DuplicateGroup {
        id,
        members: group_members,
        size: records[members[0]].meta.size,
        hash,
        kind,
        suggested_keeper: None,
    }
}


#[cfg(test)]
mod tests {
    use super::*;
    use crate::scanner::FileRecord;
    use std::path::Path;

    fn temp_dir(tag: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("ds-dup-{tag}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn record(path: &Path) -> FileRecord {
        let meta = std::fs::metadata(path).unwrap();
        FileRecord {
            path: path.to_path_buf(),
            meta: FileMeta::read(&meta),
            volume: 0,
            root: 0,
        }
    }

    fn detect_all(paths: &[PathBuf]) -> PipelineResult {
        let records: Vec<FileRecord> = paths.iter().map(|p| record(p)).collect();
        detect(
            &records,
            &IoLimiter::default(),
            Arc::new(AtomicBool::new(false)),
        )
    }

    #[test]
    fn identical_files_are_grouped() {
        let dir = temp_dir("same");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        let result = detect_all(&[a.clone(), b.clone()]);
        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].members.len(), 2);
        assert_eq!(result.groups[0].size, 5);
        assert_eq!(result.groups[0].duplicate_data(), 5);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn files_of_different_sizes_are_not_grouped() {
        let dir = temp_dir("sizes");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello world").unwrap();

        let result = detect_all(&[a, b]);
        assert!(result.groups.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn files_of_the_same_size_with_different_content_are_not_grouped() {
        let dir = temp_dir("diff");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"world").unwrap();

        let result = detect_all(&[a, b]);
        assert!(result.groups.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn several_sets_of_equal_files_of_the_same_size_are_all_found() {
        // Every file has the same size, and the first sixteen bytes are
        // the same, so the sampled hash puts them all in one group. The
        // group holds three sets of equal files, and all three have to
        // be found.
        let dir = temp_dir("subsets");
        let mut paths = Vec::new();

        for set in 0..3 {
            for copy in 0..2 {
                let path = dir.join(format!("s{set}c{copy}.bin"));
                let mut bytes = vec![b'x'; 4096];
                // The bytes that make the sets different are at the
                // end, so that the sampled head is the same for all.
                bytes[4000..4008].copy_from_slice(&(set as u64).to_le_bytes());
                std::fs::write(&path, bytes).unwrap();
                paths.push(path);
            }
        }

        let result = detect_all(&paths);
        assert_eq!(
            result.groups.len(),
            3,
            "the three sets of equal files are three groups"
        );
        for group in &result.groups {
            assert_eq!(group.members.len(), 2, "each group holds two files");
        }

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_hard_link_is_not_a_second_copy() {
        let dir = temp_dir("hardlink");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::hard_link(&a, &b).unwrap();

        // Two names for one inode hold the bytes once, so they waste the
        // space once and are not a duplicate.
        let result = detect_all(&[a, b]);
        assert!(
            result.groups.is_empty(),
            "a hard link does not waste the space twice"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_hard_link_alongside_a_real_copy_is_kept_in_the_group() {
        let dir = temp_dir("hardlink2");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        let c = dir.join("c.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::hard_link(&a, &b).unwrap();
        std::fs::write(&c, b"hello").unwrap();

        let result = detect_all(&[a, b, c]);
        assert_eq!(result.groups.len(), 1);
        assert_eq!(
            result.groups[0].independent_copies(),
            2,
            "the hard link and the copy are two files"
        );
        assert!(result.groups[0].members.iter().any(|m| m.hard_link));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn empty_files_are_not_duplicates() {
        let dir = temp_dir("empty");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"").unwrap();
        std::fs::write(&b, b"").unwrap();

        let result = detect_all(&[a, b]);
        assert!(result.groups.is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_difference_outside_the_sample_is_caught() {
        let dir = temp_dir("outside");
        let size = 4 * 1024 * 1024;
        let mut content = vec![b'x'; size];
        let a = dir.join("a.bin");
        let b = dir.join("b.bin");
        std::fs::write(&a, &content).unwrap();

        content[1_000_000] = b'y';
        std::fs::write(&b, &content).unwrap();

        let result = detect_all(&[a, b]);
        assert!(result.groups.is_empty(), "the files differ");

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn three_copies_make_one_group() {
        let dir = temp_dir("three");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        let c = dir.join("c.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"hello").unwrap();

        let result = detect_all(&[a, b, c]);
        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].members.len(), 3);
        assert_eq!(result.groups[0].duplicate_data(), 10);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn different_metadata_makes_the_group_unequal() {
        let dir = temp_dir("meta");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();

        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&b, std::fs::Permissions::from_mode(0o600)).unwrap();
        }

        let result = detect_all(&[a, b]);
        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].kind, GroupKind::MetadataDiffers);

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_group_of_three_with_one_different_file_keeps_the_two_equal_ones() {
        let dir = temp_dir("mixed");
        let a = dir.join("a.txt");
        let b = dir.join("b.txt");
        let c = dir.join("c.txt");
        std::fs::write(&a, b"hello").unwrap();
        std::fs::write(&b, b"hello").unwrap();
        std::fs::write(&c, b"hellp").unwrap();

        let result = detect_all(&[a, b, c]);
        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].members.len(), 2);

        let _ = std::fs::remove_dir_all(&dir);
    }
}
