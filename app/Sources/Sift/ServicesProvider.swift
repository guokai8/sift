import AppKit

/// The service that the Finder offers on a folder.
///
/// The Finder shows the app under Services when a folder is picked, and
/// the service asks the app to look for duplicates in that folder. It
/// is the same scan the user would start by hand, and the app opens
/// with the results of it on the screen.
@MainActor
final class ServicesProvider: NSObject {
    /// The delegate of the app, which holds the model.
    ///
    /// The delegate is weak: the provider is held by the app kit for as
    /// long as the app lives, and a strong link here would keep the
    /// delegate alive for as long.
    weak var delegate: AppDelegate?

    /// Scans the folders the Finder picked.
    ///
    /// The name of the method is the one the Info.plist says, and the
    /// system calls it with the pasteboard that holds the files.
    @objc func scanFolder(
        _ pboard: NSPasteboard,
        userData: String,
        error errorPointer: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard pboard.canReadObject(forClasses: [NSURL.self]) else {
            errorPointer.pointee = "The Finder did not give any folder." as NSString
            return
        }

        let items = pboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []

        // Only the folders are taken. A file that is picked alone has
        // no folder to scan, and the app would have nothing to do.
        let folders = items.filter { url in
            guard let number = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory else {
                return false
            }
            return number == true
        }

        guard !folders.isEmpty else {
            errorPointer.pointee = "Pick a folder to scan for duplicates." as NSString
            return
        }

        NSApp.activate(ignoringOtherApps: true)

        // The scan is started on the main actor, and the app is asked
        // for the folders. The window opens on the results.
        delegate?.scanFolders(folders)
    }
}
