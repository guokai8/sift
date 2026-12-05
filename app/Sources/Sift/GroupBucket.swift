import Foundation

/// A bucket of duplicate groups.
///
/// A bucket is a set of groups that belong together: the groups whose
/// copies live in the same folder, or that share the same name, or
/// that are the same kind of file, or that are the same size. It is
/// the unit of the organize mode: the user works through one bucket at
/// a time, and does not have to decide about six thousand files at
/// once.
///
/// The bucket does not hold its groups. The groups are read when the
/// bucket is opened, so that a list of a thousand buckets does not
/// cost a thousand groups' worth of memory.
struct GroupBucket: Identifiable, Hashable, Sendable {
    /// The key identifies the bucket.
    var id: String { key }

    /// The key of the bucket.
    ///
    /// The key is what the bucket is grouped by: a folder path, a file
    /// name, a kind or a band of size.
    var key: String

    /// The label shown for the bucket.
    var label: String

    /// The number of groups in the bucket.
    var groupCount: UInt64

    /// The number of files in the bucket.
    var files: UInt64

    /// The data that can be freed in the bucket.
    var duplicateData: UInt64

    /// The size of the duplicated data, as a string.
    var duplicateDataText: String {
        SizeText.string(fromByteCount: Int64(duplicateData))
    }

    /// The full path of the bucket, for the tooltips.
    ///
    /// A bucket of a folder shows the whole path, because the label
    /// shows only the name of the folder and two folders can have the
    /// same name.
    var detailPath: String { key }

    /// Reads a bucket out of the core's answer.
    static func read(_ raw: [String: Any]) -> GroupBucket? {
        guard let key = raw["key"] as? String,
              let label = raw["label"] as? String else {
            return nil
        }

        return GroupBucket(
            key: key,
            label: label,
            groupCount: (raw["groups"] as? NSNumber)?.uint64Value ?? 0,
            files: (raw["files"] as? NSNumber)?.uint64Value ?? 0,
            duplicateData: (raw["duplicate_data"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}

/// The buckets of a query, with the totals of everything that matched.
struct BucketPage: Sendable {
    /// The buckets on this page.
    var buckets: [GroupBucket]
    /// The number of buckets that match.
    var totalBuckets: UInt64
    /// The number of files in all the buckets.
    var totalFiles: UInt64
    /// The data that can be freed in all the buckets.
    var totalDuplicateData: UInt64

    /// The size of the duplicated data, as a string.
    var totalDuplicateDataText: String {
        SizeText.string(fromByteCount: Int64(totalDuplicateData))
    }

    /// Reads a page of buckets out of the core's answer.
    static func read(_ answer: Data) -> BucketPage {
        guard let dictionary = try? coreObject(answer) else {
            return BucketPage(buckets: [], totalBuckets: 0, totalFiles: 0, totalDuplicateData: 0)
        }

        let buckets = (dictionary["buckets"] as? [[String: Any]] ?? []).compactMap(GroupBucket.read)

        return BucketPage(
            buckets: buckets,
            totalBuckets: (dictionary["total_buckets"] as? NSNumber)?.uint64Value ?? 0,
            totalFiles: (dictionary["total_files"] as? NSNumber)?.uint64Value ?? 0,
            totalDuplicateData: (dictionary["total_duplicate_data"] as? NSNumber)?.uint64Value ?? 0
        )
    }
}

/// The way the groups are put into buckets.
///
/// The way is what the organize mode groups the duplicates by. It is
/// the answer to "how do I want to look at these?".
enum BucketBy: String, CaseIterable, Identifiable, Sendable {
    case folder
    case name
    case kind
    case category
    case size

    /// The id of the way.
    var id: String { rawValue }

    /// The name shown for the way.
    var title: String {
        switch self {
        case .folder: return String(localized: "Folder")
        case .name: return String(localized: "Name")
        case .kind: return String(localized: "Extension")
        case .category: return String(localized: "Category")
        case .size: return String(localized: "Size")
        }
    }

    /// The name the core knows the way by.
    var coreName: String { rawValue }

    /// The symbol that stands for the way.
    var symbol: String {
        switch self {
        case .folder: return "folder"
        case .name: return "textformat"
        case .kind: return "doc.on.doc"
        case .category: return "square.grid.2x2"
        case .size: return "chart.bar"
        }
    }

    /// The line under the name in the menu.
    var explanation: String {
        switch self {
        case .folder:
            return String(localized: "Groups the duplicates by the folder they are in.")
        case .name:
            return String(localized: "Groups the duplicates by their file name.")
        case .kind:
            return String(localized: "Groups the duplicates by the extension of their name.")
        case .category:
            return String(localized: "Groups the duplicates by the kind of file they are: images, documents, archives, and so on.")
        case .size:
            return String(localized: "Groups the duplicates by how big they are.")
        }
    }
}
