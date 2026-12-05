import Foundation

/// The way the groups of the results list are grouped.
///
/// The list shows the groups one by one, or grouped by the kind of file
/// they are. The kind is the one the app already knows: images,
/// documents, archives, audio, video, code, and the files that are in
/// none of them.
enum GroupBy: String, CaseIterable, Identifiable, Sendable {
    /// One group after another, with no grouping.
    case none

    /// The groups by the kind of file they are.
    case kind

    /// The id of the way.
    var id: String { rawValue }

    /// The name shown in the picker.
    var title: String {
        switch self {
        case .none: return String(localized: "None")
        case .kind: return String(localized: "Category")
        }
    }

    /// The symbol that stands for the way.
    var symbol: String {
        switch self {
        case .none: return "list.bullet"
        case .kind: return "square.grid.2x2"
        }
    }

    /// The line under the name in the picker.
    var explanation: String {
        switch self {
        case .none:
            return String(localized: "Shows the duplicate groups one by one.")
        case .kind:
            return String(localized: "Groups the duplicates by the kind of file they are.")
        }
    }
}

/// A group of duplicate groups, under a heading.
///
/// The heading says what the groups below it are, and how much there is
/// in them. The size that can be freed is the number the user reads
/// first, so it is the one the heading leads with.
struct CategorySection: Identifiable {
    /// The category the groups are in.
    var category: FileCategory

    /// The groups of the category.
    var groups: [DuplicateGroup]

    /// The id of the section.
    var id: String { category.rawValue }

    /// The number of groups in the section.
    var groupCount: Int { groups.count }

    /// The number of files in the section.
    ///
    /// The number is counted when the section is made and not when the
    /// heading is drawn: the heading is drawn again every time the
    /// window changes, and a walk of a thousand groups for every draw
    /// is a walk that is made a thousand times for nothing.
    var fileCount: Int

    /// The size that can be freed in the section.
    ///
    /// The size is counted when the section is made, for the same
    /// reason as the number of files.
    var duplicateData: UInt64

    /// The size of all the files in the section.
    ///
    /// The size is counted when the section is made, for the same
    /// reason as the number of files.
    var totalSize: UInt64

    /// The size of all the files, as a string.
    var totalSizeText: String {
        SizeText.string(fromByteCount: Int64(totalSize))
    }

    /// The size that can be freed, as a string.
    var duplicateDataText: String {
        SizeText.string(fromByteCount: Int64(duplicateData))
    }

    /// Makes a section out of its groups.
    init(category: FileCategory, groups: [DuplicateGroup]) {
        self.category = category
        self.groups = groups

        var files = 0
        var freeable: UInt64 = 0
        var total: UInt64 = 0

        for group in groups {
            files += group.copyCount
            freeable += group.size * UInt64(max(0, group.copyCount - 1))
            total += group.size * UInt64(group.copyCount)
        }

        fileCount = files
        duplicateData = freeable
        totalSize = total
    }
}

extension Array where Element == DuplicateGroup {
    /// The groups, grouped by the category they are in.
    ///
    /// The categories come in the order of the app's own list, so that
    /// the images are always above the documents. The files that are in
    /// no kind of their own are last.
    ///
    /// A group is in the category of its first copy. The copies of a
    /// group are usually of one kind, and the first one is the one the
    /// name of the group is taken from.
    func groupedByCategory() -> [CategorySection] {
        var buckets: [FileCategory: [DuplicateGroup]] = [:]

        for group in self {
            let path = group.members.first?.path ?? ""
            buckets[FileCategory.category(of: path), default: []].append(group)
        }

        return FileCategory.allCases.compactMap { category in
            guard let groups = buckets[category], !groups.isEmpty else { return nil }
            return CategorySection(category: category, groups: groups)
        }
    }
}
