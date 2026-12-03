import Foundation

/// A picture that was found to look like another one.
///
/// The groups are a suggestion, not a verdict: two pictures that look
/// the same may still be two pictures the user wants to keep, and the
/// user says which one goes.
struct SimilarGroup: Identifiable, Hashable, Sendable {
    /// The id of the group.
    var id: UInt64
    /// How far apart the two ends of the group are.
    ///
    /// The group is built by chains, so this is the distance between
    /// the ends of the chain and not the distance between any two
    /// pictures of it. A small number means the pictures look the same;
    /// a large one means the chain is a stretch.
    var distance: UInt32
    /// The pictures in the group.
    var members: [SimilarMember]

    /// The number of the pictures in the group.
    var copyCount: Int { members.count }

    /// The bytes that the extra copies take.
    var reclaimable: UInt64 {
        var seen = Set<UInt64>()
        var total: UInt64 = 0
        for member in members where seen.insert(member.hash).inserted {
            total += member.size
        }
        return total
    }

    /// The reclaimable bytes, as a string.
    var reclaimableText: String {
        SizeText.string(fromByteCount: Int64(reclaimable))
    }

    /// The name shown for the group.
    var displayName: String {
        members.first.map { ($0.path as NSString).lastPathComponent } ?? "Unknown"
    }
}

/// A picture in a group of similar pictures.
struct SimilarMember: Identifiable, Hashable, Sendable {
    /// The path identifies the picture.
    var id: String { path }

    /// The path of the picture.
    var path: String
    /// The hash of what the picture looks like.
    var hash: UInt64
    /// The logical size of the picture.
    var size: UInt64
    /// The volume the picture lives on.
    var volume: UInt32

    /// The name of the picture.
    var name: String { (path as NSString).lastPathComponent }

    /// The directory the picture is in.
    var directory: String { (path as NSString).deletingLastPathComponent }

    /// The size, as a string.
    var sizeText: String {
        SizeText.string(fromByteCount: Int64(size))
    }
}

/// The answer of a search for similar pictures.
struct SimilarPage: Sendable {
    /// The groups that were found.
    var groups: [SimilarGroup]
    /// The number of pictures that were hashed.
    var hashed: UInt64
    /// The number of pictures that could not be hashed.
    var unreadable: UInt64

    /// The bytes that could be freed, as a string.
    var reclaimableText: String {
        let total = groups.reduce(0) { $0 + $1.reclaimable }
        return SizeText.string(fromByteCount: Int64(total))
    }

    /// Reads the answer of the core.
    static func read(_ answer: Data) -> SimilarPage {
        guard let dictionary = try? coreObject(answer) else {
            return SimilarPage(groups: [], hashed: 0, unreadable: 0)
        }

        let rawGroups = dictionary["groups"] as? [[String: Any]] ?? []

        let groups = rawGroups.compactMap { raw -> SimilarGroup? in
            guard let id = (raw["id"] as? NSNumber)?.uint64Value else { return nil }

            let members = (raw["members"] as? [[String: Any]] ?? []).compactMap { member -> SimilarMember? in
                guard let path = member["path"] as? String else { return nil }
                return SimilarMember(
                    path: path,
                    hash: (member["hash"] as? NSNumber)?.uint64Value ?? 0,
                    size: (member["size"] as? NSNumber)?.uint64Value ?? 0,
                    volume: (member["volume"] as? NSNumber)?.uint32Value ?? 0
                )
            }

            return SimilarGroup(
                id: id,
                distance: (raw["distance"] as? NSNumber)?.uint32Value ?? 0,
                members: members
            )
        }

        return SimilarPage(
            groups: groups,
            hashed: (dictionary["hashed"] as? NSNumber)?.uint64Value ?? 0,
            unreadable: (dictionary["unreadable"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}

/// A folder that holds nothing.
struct EmptyFolder: Identifiable, Hashable, Sendable {
    /// The path identifies the folder.
    var id: String { path }

    /// The path of the folder.
    var path: String
    /// The number of empty folders inside it.
    var emptyChildren: Int
    /// Whether the folder is in the home directory.
    var isInHome: Bool

    /// The name of the folder.
    var name: String { (path as NSString).lastPathComponent }

    /// The directory the folder is in.
    var directory: String { (path as NSString).deletingLastPathComponent }
}

/// The answer of a search for empty folders.
struct EmptyFolderPage: Sendable {
    /// The folders that were found.
    var folders: [EmptyFolder]
    /// The number of folders that were looked at.
    var visited: UInt64

    /// Reads the answer of the core.
    static func read(_ answer: Data) -> EmptyFolderPage {
        guard let dictionary = try? coreObject(answer) else {
            return EmptyFolderPage(folders: [], visited: 0)
        }

        let rawDirs = dictionary["dirs"] as? [[String: Any]] ?? []

        let folders = rawDirs.compactMap { raw -> EmptyFolder? in
            guard let path = raw["path"] as? String else { return nil }
            return EmptyFolder(
                path: path,
                emptyChildren: (raw["empty_children"] as? NSNumber)?.intValue ?? 0,
                isInHome: (raw["in_home"] as? NSNumber)?.boolValue ?? false
            )
        }

        return EmptyFolderPage(
            folders: folders,
            visited: (dictionary["visited"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}
