import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The folders that were dropped on the window.
///
/// The file of a dropped item is not there yet when the item is
/// dropped: the name is, and the file itself comes later. The name is
/// not a path, and a path made of a name alone points at nothing.
///
/// The file of every item is asked for, and the items that turn out to
/// be folders are given back.
@MainActor
enum DroppedFolders {
    /// The folders of the items that were dropped.
    ///
    /// The items are asked for one by one and not all at once, because
    /// the answer comes back on a queue of its own.
    static func load(from providers: [NSItemProvider]) async -> [URL] {
        var folders: [URL] = []

        for provider in providers {
            guard let url = await loadURL(from: provider) else { continue }

            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                continue
            }

            folders.append(url)
        }

        return folders
    }

    /// The file of a dropped item.
    ///
    /// The answer comes back as a URL or as data, and the two are told
    /// apart by what the item says it has. An item that is a file URL
    /// gives a URL, and an item that is not gives data that holds a
    /// URL.
    private static func loadURL(from provider: NSItemProvider) async -> URL? {
        let identifier = UTType.fileURL.identifier

        if provider.hasItemConformingToTypeIdentifier(identifier),
           let url = await loadURLValue(from: provider, identifier: identifier) {
            return url
        }

        // The item may only carry the data of the file. The data of a
        // file URL is the bytes of a path.
        let dataIdentifier = UTType.data.identifier

        guard provider.hasItemConformingToTypeIdentifier(dataIdentifier),
              let data = await loadDataValue(from: provider, identifier: dataIdentifier) else {
            return nil
        }

        return URL(dataRepresentation: data, relativeTo: nil)
    }

    /// The URL of a dropped item, asked for once.
    private static func loadURLValue(from provider: NSItemProvider, identifier: String) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { value, _ in
                let url = value as? URL
                Task { @MainActor in
                    continuation.resume(returning: url)
                }
            }
        }
    }

    /// The data of a dropped item, asked for once.
    private static func loadDataValue(from provider: NSItemProvider, identifier: String) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: identifier, options: nil) { value, _ in
                let data = value as? Data
                Task { @MainActor in
                    continuation.resume(returning: data)
                }
            }
        }
    }
}
