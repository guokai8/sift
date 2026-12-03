import Foundation

/// The tags of a file, as macOS keeps them.
///
/// macOS keeps the Finder tags in an extended attribute. The value is a
/// list of names, written as a binary property list. The app writes and
/// reads the attribute itself, so that the tags show up in Finder too.
///
/// The attribute is written and read with the system's own calls, and
/// not with a property list of its own, so that the app and Finder
/// always read the same thing.
enum FileTag {
    /// The attribute the tags live in.
    static let attributeName = "com.apple.metadata:_kMDItemUserTags"

    /// The tags of a file.
    ///
    /// A file that cannot be read has no tags, and not an error: the
    /// file might have been moved since the scan, and that is not a
    /// reason to stop the app.
    static func tags(of path: String) -> [String] {
        let size = getxattr(path, attributeName, nil, 0, 0, 0)
        guard size > 0 else { return [] }

        var buffer = [UInt8](repeating: 0, count: size)
        let read = buffer.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return -1 }
            return getxattr(path, attributeName, base, size, 0, 0)
        }

        guard read > 0 else { return [] }

        let data = Data(buffer[0..<read])

        guard let names = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ) as? [String] else {
            return []
        }

        return names.sorted()
    }

    /// Sets the tags of a file.
    ///
    /// An empty list removes the attribute, which is how the tags are
    /// taken off a file.
    static func setTags(_ tags: [String], of path: String) -> Bool {
        let names = Array(Set(tags)).sorted()

        if names.isEmpty {
            return removexattr(path, attributeName, 0) == 0
        }

        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: names,
            format: .binary,
            options: 0
        ) else {
            return false
        }

        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return setxattr(path, attributeName, base, data.count, 0, 0) == 0
        }
    }

    /// Adds tags to a file, keeping the ones that are already there.
    static func addTags(_ names: [String], to path: String) -> Bool {
        setTags(Self.tags(of: path) + names, of: path)
    }

    /// Takes tags off a file, keeping the other ones.
    static func removeTags(_ names: [String], from path: String) -> Bool {
        let kept = Self.tags(of: path).filter { !names.contains($0) }
        return setTags(kept, of: path)
    }
}
