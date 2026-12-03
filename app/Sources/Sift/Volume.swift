import Foundation

/// A mounted volume, as the app shows it.
struct Volume: Identifiable, Hashable, Sendable {
    /// The index the core uses to name this volume.
    var id: UInt32 { index }

    /// The index the core uses to name this volume.
    var index: UInt32
    /// The name of the volume.
    var name: String
    /// The mount point.
    var mount: String
    /// The volume UUID, when the filesystem records one.
    var uuid: String?
    /// The filesystem type.
    var fileSystem: String
    /// Whether the volume is internal to this Mac.
    var isInternal: Bool
    /// Whether the volume is removable.
    var isRemovable: Bool
    /// Whether the volume is read-only.
    var isReadOnly: Bool
    /// The total capacity in bytes.
    var capacity: UInt64?
    /// The free space in bytes.
    var freeSpace: UInt64?

    /// Whether the volume is an external device.
    var isExternal: Bool { !isInternal }

    /// The icon the sidebar shows.
    ///
    /// The icon says what kind of volume it is, so that the user can
    /// tell an internal disk from an external one, a disc from a share.
    var symbol: String {
        if fileSystem == "smbfs" || fileSystem == "nfs" || fileSystem == "webdav" {
            return "network"
        }
        if fileSystem == "cd9660" || fileSystem == "udf" {
            return "opticaldiscdrive"
        }
        if isInternal { return "internaldrive" }
        if isRemovable { return "externaldrive.connected.to.line.below" }
        return "externaldrive"
    }

    /// The identity the cleanup permission is remembered by.
    ///
    /// A volume that records no UUID is remembered by where it is
    /// mounted. The permission is still for the disk and not for the
    /// path, because the core checks the identity of the disk itself.
    var identity: String {
        if let uuid, !uuid.isEmpty { return uuid }
        return "mount:\(mount)"
    }

    /// The capacity, as a string.
    var capacityText: String {
        guard let capacity else { return "Unknown" }
        return SizeText.string(fromByteCount: Int64(capacity))
    }

    /// The free space, as a string.
    var freeSpaceText: String {
        guard let freeSpace else { return "Unknown" }
        return SizeText.string(fromByteCount: Int64(freeSpace))
    }
}

/// Reads volumes out of the core's answer.
@MainActor
extension Volume {
    /// Builds the volumes from the core's answer.
    static func list(from core: Core) async -> [Volume] {
        guard let data = try? await core.call(["command": "list_volumes"]),
              let array = try? coreObjects(data)
        else {
            return []
        }

        return array.compactMap { entry in
            guard let index = (entry["index"] as? NSNumber)?.uint32Value else { return nil }
            let mount = entry["mount"] as? String ?? "/"
            return Volume(
                index: index,
                name: Volume.displayName(
                    fallback: entry["name"] as? String ?? "Unknown",
                    mount: mount
                ),
                mount: mount,
                uuid: entry["uuid"] as? String,
                fileSystem: entry["fs_type"] as? String ?? "unknown",
                isInternal: (entry["internal"] as? NSNumber)?.boolValue ?? false,
                isRemovable: (entry["removable"] as? NSNumber)?.boolValue ?? false,
                isReadOnly: (entry["read_only"] as? NSNumber)?.boolValue ?? false,
                capacity: (entry["capacity"] as? NSNumber)?.uint64Value,
                freeSpace: (entry["free_space"] as? NSNumber)?.uint64Value
            )
        }
    }

    /// The name the app shows for a volume.
    ///
    /// The name of a volume is not the name of the folder it is mounted
    /// in. A disk image is mounted in a folder of `/Volumes` that the
    /// system made up, `dmg.AkU1hJ` or the like, and the volume itself
    /// is called something else. The system knows the name of the
    /// volume, so the system is asked for it.
    ///
    /// The name of the folder is used when the system has none: a
    /// volume that was mounted by hand has no name of its own, and the
    /// folder it is in is the best there is.
    static func displayName(fallback: String, mount: String) -> String {
        let url = URL(fileURLWithPath: mount)

        guard let values = try? url.resourceValues(
            forKeys: [.volumeLocalizedNameKey, .volumeNameKey]
        ) else {
            return fallback
        }

        let name = values.volumeLocalizedName ?? values.volumeName

        guard let name, !name.isEmpty else { return fallback }

        // A name that is the folder's name again is no name at all.
        let folderName = URL(fileURLWithPath: mount).lastPathComponent
        guard name != folderName else { return fallback }

        return name
    }
}
