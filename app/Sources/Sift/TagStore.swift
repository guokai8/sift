import Foundation

/// The tags of the files that are shown.
///
/// The tags of a file are read when the file is shown and not before:
/// a scan of a whole drive produces far more files than the window ever
/// shows, and reading the attribute of every one of them would cost a
/// trip to the disk for each.
///
/// The store keeps a fixed number of files, so that a window that is
/// left open and scrolled through everything does not keep every tag in
/// memory.
@MainActor
final class TagStore: ObservableObject {
    /// The tags of each file, by path.
    private var tags: [String: [String]] = [:]

    /// The order the files were looked at in.
    ///
    /// The file that was looked at last is the one that is kept longest.
    private var order: [String] = []

    /// The number of files the store keeps the tags of.
    private static let limit = 2_000

    /// The tags of a file.
    func tags(of path: String) -> [String] {
        if let known = tags[path] {
            return known
        }

        let read = FileTag.tags(of: path)
        store(read, for: path)
        return read
    }

    /// The tags of a file, if they have been read.
    ///
    /// The answer is empty when the tags have not been read yet, and it
    /// does not read them: the caller that draws a row must not wait for
    /// the disk.
    func knownTags(of path: String) -> [String] {
        tags[path] ?? []
    }

    /// Keeps the tags of a file.
    func store(_ value: [String], for path: String) {
        tags[path] = value
        order.removeAll { $0 == path }
        order.insert(path, at: 0)

        while order.count > Self.limit {
            let oldest = order.removeLast()
            tags[oldest] = nil
        }
    }

    /// The names of every tag that is in use.
    ///
    /// The names are collected from the files that are shown, and they
    /// are what the tag menu offers.
    func knownNames() -> [String] {
        var names: Set<String> = []
        for value in tags.values {
            names.formUnion(value)
        }
        return names.sorted()
    }
}
