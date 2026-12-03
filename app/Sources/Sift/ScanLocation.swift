import Foundation

/// Where the app is looking.
///
/// The location is what the results are shown for: every drive, one
/// drive, or one folder. The toolbar shows it as a button, and the menu
/// of the button is the list of the places there are.
enum ScanLocation: Hashable, Sendable {
    /// Every drive and folder that was scanned.
    case all
    /// One volume, by the index the core gives it.
    case volume(UInt32)
    /// One folder.
    case folder(URL)

    /// The name that is shown for the location.
    func name(volumes: [Volume]) -> String {
        switch self {
        case .all:
            return "All Locations"
        case .volume(let index):
            return volumes.first { $0.index == index }?.name ?? "Drive \(index)"
        case .folder(let url):
            return url.lastPathComponent
        }
    }

    /// The symbol that is shown for the location.
    func symbol(volumes: [Volume]) -> String {
        switch self {
        case .all:
            return "square.grid.2x2"
        case .volume(let index):
            return volumes.first { $0.index == index }?.symbol ?? "internaldrive"
        case .folder:
            return "folder"
        }
    }

    /// The volume the location is on, if it is on one.
    ///
    /// A folder is on the volume that holds it, which is what the
    /// results are filtered by when a folder is chosen.
    func volumeIndex(volumes: [Volume]) -> UInt32? {
        switch self {
        case .all:
            return nil
        case .volume(let index):
            return index
        case .folder(let url):
            let path = url.path
            var best: (index: UInt32, length: Int)?

            for volume in volumes {
                let mount = volume.mount
                let prefix = mount.hasSuffix("/") ? mount : mount + "/"
                guard path == mount || path.hasPrefix(prefix) else { continue }
                if best == nil || mount.count > (best?.length ?? 0) {
                    best = (volume.index, mount.count)
                }
            }

            return best?.index
        }
    }

    /// Whether a file is in the location.
    ///
    /// A volume holds the files that are on it, and a folder holds the
    /// files under it.
    ///
    /// This is the plain answer, and it looks the volume up again for
    /// every file that is asked about. The app uses `pathPrefix` and
    /// `contains(path:prefix:)` instead, which ask the same question
    /// without the search. This one is the answer that they are
    /// checked against.
    func contains(path: String, volumes: [Volume]) -> Bool {
        switch self {
        case .all:
            return true
        case .volume(let index):
            guard let volume = volumes.first(where: { $0.index == index }) else { return true }
            let mount = volume.mount
            let prefix = mount.hasSuffix("/") ? mount : mount + "/"
            return path == mount || path.hasPrefix(prefix)
        case .folder(let url):
            // The paths of the files are the paths as they are written,
            // so the folder is used as it is written as well.
            let folder = url.path
            let prefix = folder.hasSuffix("/") ? folder : folder + "/"
            return path.hasPrefix(prefix) || path == folder
        }
    }

    /// The prefix that the files of the location have, if it has one.
    ///
    /// The prefix is the same for every file of the location, so it is
    /// worked out once and then used for every file. A location of
    /// `nil` means that every file is in it.
    ///
    /// The volumes are given by their index, so that a volume is not
    /// looked up again for every file that is checked.
    func pathPrefix(volumesByIndex: [UInt32: Volume]) -> String? {
        switch self {
        case .all:
            return nil
        case .volume(let index):
            guard let volume = volumesByIndex[index] else { return nil }
            let mount = volume.mount
            return mount.hasSuffix("/") ? mount : mount + "/"
        case .folder(let url):
            let folder = url.path
            return folder.hasSuffix("/") ? folder : folder + "/"
        }
    }

    /// Whether a file is in the location, given its prefix.
    ///
    /// This is the same question as `contains`, asked with a prefix
    /// that has already been worked out. The place itself is in the
    /// place, so a file whose path is the prefix without its last
    /// slash is in it as well.
    func contains(path: String, prefix: String?) -> Bool {
        guard let prefix else { return true }
        if path.hasPrefix(prefix) { return true }
        return path == String(prefix.dropLast())
    }
}
