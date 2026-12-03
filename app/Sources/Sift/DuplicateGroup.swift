import Foundation

/// A duplicate file group, as the app shows it.
struct DuplicateGroup: Identifiable, Hashable, Sendable {
    /// The id of the group.
    var id: UInt64
    /// The logical size of one copy.
    var size: UInt64
    /// The content hash, as hex.
    var hash: String
    /// Whether the members have identical metadata.
    var hasIdenticalMetadata: Bool
    /// The members of the group.
    var members: [GroupMember]

    /// The number of independent copies.
    var copyCount: Int { members.count }

    /// The size, as a string.
    var sizeText: String {
        SizeText.string(fromByteCount: Int64(size))
    }

    /// The duplicated data, as a string.
    var duplicateDataText: String {
        SizeText.string(
            fromByteCount: Int64(size * UInt64(max(0, copyCount - 1)))
        )
    }

    /// The name shown for the group.
    ///
    /// The group is shown under the name of its first member. Two files
    /// with different names but the same content share a group, and the
    /// user sees both names when the group is expanded.
    var displayName: String {
        members.first?.name ?? "Unknown"
    }

    /// The name of a member.
    static func name(of path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

/// A file in a duplicate group.
struct GroupMember: Identifiable, Hashable, Sendable {
    /// The path identifies the member.
    var id: String { path }

    /// The path of the file.
    var path: String
    /// The volume the file lives on.
    var volume: UInt32
    /// The logical size.
    var size: UInt64
    /// The modification time.
    var modified: Int64
    /// The inode.
    var inode: UInt64
    /// The device the file is on.
    var device: UInt64
    /// The number of names the file has.
    var hardLinkCount: UInt64
    /// Whether this member is a hard link of another member.
    var isHardLink: Bool
    /// The verification state.
    var verification: String
    /// Whether the user chose this file as the keeper.
    var isKeeper: Bool
    /// The Finder tags of the file.
    var tags: [String] = []

    /// The name of the file.
    var name: String { DuplicateGroup.name(of: path) }

    /// The directory the file is in.
    var directory: String { (path as NSString).deletingLastPathComponent }

    /// The modification date.
    var modifiedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(modified))
    }

    /// The size, as a string.
    var sizeText: String {
        SizeText.string(fromByteCount: Int64(size))
    }
}

/// The formatter of the sizes.
///
/// The formatter is made once and not for every size: a row of the list
/// shows two sizes, and the list is drawn again every time the window
/// changes. A new formatter for every size is a formatter that is made
/// thousands of times for nothing.
///
/// The formatter is not safe to use from two threads at once, and it is
/// behind a lock so that it can be used from any of them.
enum SizeText {
    /// The formatter of the sizes of the files.
    ///
    /// The formatter is behind the lock and is not safe to use from two
    /// threads at once, and the lock is what makes it safe.
    nonisolated(unsafe) private static let file: Foundation.ByteCountFormatter = {
        let formatter = Foundation.ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    /// The lock of the formatter.
    private static let lock = NSLock()

    /// The size, as a string.
    static func string(fromByteCount count: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        return file.string(fromByteCount: count)
    }
}

/// A page of groups.
struct GroupPage: Sendable {
    /// The groups on the page.
    var groups: [DuplicateGroup]
    /// The total number of groups.
    var total: UInt64
    /// The total duplicated data in bytes.
    var duplicateData: UInt64
    /// The total number of files in the groups.
    var files: UInt64

    /// The duplicated data, as a string.
    var duplicateDataText: String {
        SizeText.string(fromByteCount: Int64(duplicateData))
    }

    /// Reads a page out of the core's answer.
    static func read(_ answer: Data) -> GroupPage {
        guard let dictionary = try? coreObject(answer) else {
            return GroupPage(groups: [], total: 0, duplicateData: 0, files: 0)
        }

        let rawGroups = dictionary["groups"] as? [[String: Any]] ?? []

        let groups = rawGroups.compactMap { raw -> DuplicateGroup? in
            guard let id = (raw["id"] as? NSNumber)?.uint64Value else { return nil }

            let members = (raw["members"] as? [[String: Any]] ?? []).compactMap { member -> GroupMember? in
                guard let path = member["path"] as? String else { return nil }
                return GroupMember(
                    path: path,
                    volume: (member["volume"] as? NSNumber)?.uint32Value ?? 0,
                    size: (member["size"] as? NSNumber)?.uint64Value ?? 0,
                    modified: (member["mtime"] as? NSNumber)?.int64Value ?? 0,
                    inode: (member["ino"] as? NSNumber)?.uint64Value ?? 0,
                    device: (member["dev"] as? NSNumber)?.uint64Value ?? 0,
                    hardLinkCount: (member["nlink"] as? NSNumber)?.uint64Value ?? 0,
                    isHardLink: (member["hard_link"] as? NSNumber)?.boolValue ?? false,
                    verification: member["verification"] as? String ?? "Pending",
                    isKeeper: (member["keeper"] as? NSNumber)?.boolValue ?? false
                )
            }

            return DuplicateGroup(
                id: id,
                size: (raw["size"] as? NSNumber)?.uint64Value ?? 0,
                hash: raw["hash"] as? String ?? "",
                hasIdenticalMetadata: (raw["identical_metadata"] as? NSNumber)?.boolValue ?? false,
                members: members
            )
        }

        return GroupPage(
            groups: groups,
            total: (dictionary["total"] as? NSNumber)?.uint64Value ?? 0,
            duplicateData: (dictionary["duplicate_data"] as? NSNumber)?.uint64Value ?? 0,
            files: (dictionary["files"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}
