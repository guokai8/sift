import Foundation
import IOKit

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

    /// The device class, as the core names it.
    ///
    /// The class decides how many reads may run at once on the volume.
    /// A solid state drive takes sixteen, a rotating disk takes two.
    /// The app says what it knows, so that the core does not have to
    /// guess, and so that a drive that is attached from the outside is
    /// not read as fast as the one inside.
    ///
    /// A volume whose class nobody knows says so, and the core asks the
    /// system about the disk itself.
    var deviceClass: String = "unknown"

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
                freeSpace: (entry["free_space"] as? NSNumber)?.uint64Value,
                deviceClass: Volume.deviceClass(
                    mount: mount,
                    isInternal: (entry["internal"] as? NSNumber)?.boolValue ?? false,
                    fileSystem: entry["fs_type"] as? String ?? ""
                )
            )
        }
    }

    /// What kind of disk the volume is.
    ///
    /// The answer decides how many reads may run at once on the volume.
    /// A solid state drive takes sixteen of them, a rotating disk takes
    /// two, and a network share takes two as well, because it is slow
    /// however the disk behind it is.
    static func deviceClass(mount: String, isInternal: Bool, fileSystem: String) -> String {
        // A network volume is slow however the disk behind it is.
        if fileSystem.hasPrefix("smb")
            || fileSystem.hasPrefix("nfs")
            || fileSystem.hasPrefix("webdav")
            || fileSystem.hasPrefix("ftp")
            || fileSystem.hasPrefix("afp")
            || fileSystem.hasPrefix("cifs")
        {
            return "image_or_network"
        }

        // A disk image or a card is a file on some other disk.
        if fileSystem.hasPrefix("msdos") || fileSystem.hasPrefix("exfat") {
            return "removable_flash"
        }

        if spinsSlowly(mount: mount) {
            return "mechanical"
        }

        return isInternal ? "internal_ssd" : "external_ssd"
    }

    /// Whether the disk behind the mount point spins.
    ///
    /// The mount point is asked for the name the system gave the disk,
    /// and the registry is asked about that name. The registry says
    /// what kind of medium the disk is, and a disk that says "Solid
    /// State" is read faster than one that says "Disk".
    ///
    /// A disk that cannot be found, or that does not say, is not called
    /// a spinning disk: it is read as a solid state drive, which is the
    /// faster of the two.
    private static func spinsSlowly(mount: String) -> Bool {
        guard let name = bsdName(of: mount) else { return false }

        // The registry is asked about the disk by its name, so that the
        // answer comes from the right disk and not from whichever one
        // the registry happens to offer first.
        guard let matching = IOServiceMatching("IOMedia") else {
            return false
        }

        let key = "BSD Name" as CFString
        let value = name as CFString

        CFDictionarySetValue(
            matching,
            Unmanaged.passUnretained(key).toOpaque(),
            Unmanaged.passUnretained(value).toOpaque()
        )

        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)

        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }

        // The medium is held by the driver of the disk, which is above
        // the media in the registry. The search walks up to find it.
        guard let found = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            "Device Characteristics" as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)
        ) else {
            return false
        }

        let characteristics = found as? [String: Any] ?? [:]
        let medium = characteristics["Medium Type"] as? String ?? ""

        // The medium of a spinning disk is called "Disk" or "Optical".
        // Everything else is a solid state drive.
        return medium == "Disk" || medium == "Optical"
    }

    /// The name the system gave the disk behind the mount point.
    ///
    /// The name looks like `disk0` and it is what the registry knows
    /// the disk by. The mount point of a slice is `disk0s2`, and the
    /// disk behind it is `disk0`.
    private static func bsdName(of mount: String) -> String? {
        var info = statfs()
        guard statfs(mount, &info) == 0 else { return nil }

        let raw = withUnsafePointer(to: &info.f_mntfromname) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { cString in
                String(cString: cString)
            }
        }

        // The name is a path, and the last part of it is the name.
        var name = raw

        if let slash = name.lastIndex(of: "/") {
            name = String(name[name.index(after: slash)...])
        }

        // The name of a slice is the name of the disk with a suffix.
        // `disk0s2` and `disk0s1s1` are both slices of `disk0`.
        if name.hasPrefix("disk") {
            let digits = name.dropFirst(4).prefix(while: { $0.isNumber })
            name = "disk" + digits
        }

        return name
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
