import SwiftUI
import AppKit
import QuickLookUI
import QuickLookThumbnailing

/// The Quick Look panel.
///
/// This is the system's own panel, the same one that opens when the
/// space bar is pressed in Finder. It shows the picked files, it moves
/// between them with the arrow keys, and it closes with the space bar
/// or the escape key.
@MainActor
final class QuickLookController: NSObject, ObservableObject {
    /// The files the panel shows.
    @Published private(set) var items: [URL] = []

    /// Whether the panel is open.
    ///
    /// The flag of the app is not the only thing that is looked at:
    /// the panel is the system's own, and it can be closed by the user
    /// with the escape key or by another app that is holding it. The
    /// panel tells the app when it is let go of, and the flag follows.
    @Published private(set) var isOpen = false

    /// The panel.
    private var panel: QLPreviewPanel? { QLPreviewPanel.shared() }

    /// The panel needs a data source and a delegate; it keeps weak
    /// references to both, so they are held here.
    private let source = PreviewSource()

    override init() {
        super.init()
        source.controller = self
    }

    /// Shows the files, or closes the panel if it is already open.
    func toggle(_ urls: [URL]) {
        guard !urls.isEmpty else { return }

        guard let panel else { return }

        // The panel is closed when it is showing, and opened when it
        // is not.
        //
        // The panel is asked and not the flag of the app: the user
        // closes the panel with the escape key, and the flag of the app
        // does not know about that.
        if isOpen {
            if panel.isVisible {
                close()
                return
            }

            // The panel is not showing any more, so the flag of the app
            // was out of date. The panel opens again.
            isOpen = false
        }

        show(urls)
    }

    /// Shows the files.
    ///
    /// The panel is opened and not toggled: the files are shown, and
    /// the panel does not close because it happened to be open.
    func show(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let panel else { return }

        items = urls
        source.items = urls

        // The panel is a child of the app's window, so that it follows
        // the window and closes with it.
        //
        // The window is asked for and not taken from the key window:
        // the key window is the panel itself once the panel is open,
        // and the panel cannot be its own parent.
        if let window = hostWindow {
            panel.parent = window
        }

        // The data source is set again and not only at the start. The
        // system takes the panel back from the app when the window in
        // front changes, and the panel then shows nothing at all.
        panel.dataSource = source
        panel.delegate = source
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)

        isOpen = true
    }

    /// Closes the panel.
    func close() {
        panel?.orderOut(nil)
        isOpen = false
        items = []
        source.items = []
    }

    /// The panel has been let go of.
    ///
    /// The system calls this when the panel is closed, whether it was
    /// closed by the escape key, by the close button or by another app
    /// that took the panel. The flag of the app follows it, so that the
    /// next time the panel is asked for, it opens again.
    func panelWasReleased() {
        isOpen = false
        items = []
        source.items = []
    }

    /// The window the panel belongs to.
    ///
    /// The panel is a child of the app's own window, and not of the
    /// window that happens to be in front: the key window is the panel
    /// itself once the panel is open, and the panel cannot be its own
    /// parent.
    ///
    /// The window of the app is found by its title and not by its
    /// class: the class of the window of a SwiftUI app is an
    /// implementation detail that can change with the system, and a
    /// window that is not found leaves the panel without a parent, and
    /// a panel without a parent does not come to the front.
    private var hostWindow: NSWindow? {
        let windows = NSApp.windows

        if let window = windows.first(where: { $0.title == "Sift" && !$0.isSheet }) {
            return window
        }

        // The panel is a window as well, and it must not be its own
        // parent.
        if let window = windows.first(where: {
            $0.isVisible && $0.canBecomeKey && $0 !== panel
        }) {
            return window
        }

        if let window = NSApp.mainWindow, window !== panel {
            return window
        }

        return nil
    }
}

/// The data source and delegate of the Quick Look panel.
///
/// Quick Look holds these weakly, so they need an owner of their own.
private final class PreviewSource: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    /// The controller that owns this.
    weak var controller: QuickLookController?

    /// The files the panel shows.
    var items: [URL] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard items.indices.contains(index) else { return nil }
        return items[index] as NSURL
    }

    /// The panel has been let go of.
    ///
    /// The system calls this when the panel closes. The flag of the app
    /// follows it, so that the space bar opens the panel again the next
    /// time it is pressed.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        let controller = self.controller
        Task { @MainActor in
            controller?.panelWasReleased()
        }
    }
}

/// A thumbnail of a file, drawn by Quick Look.
///
/// The thumbnail is made off the main thread and shown when it is
/// ready, so that a large file does not hold the window up.
///
/// The picture is made once and then kept. The view is updated every
/// time the window changes, and a thumbnail that is asked for again
/// and again would keep the disk busy for nothing.
struct FileThumbnail: NSViewRepresentable {
    /// The file to show.
    let url: URL

    /// The size of the thumbnail.
    var size = CGSize(width: 200, height: 200)

    /// The pictures that are already made.
    ///
    /// The cache is shared by every picture of the window. It used to
    /// be one cache per picture, and a list of a hundred rows had a
    /// hundred caches: the pictures were made again and again, and the
    /// disk was busy for nothing while the list was scrolled.
    ///
    /// The cache is held by the window and not by the picture, so that
    /// the picture is a value and not a piece of state that SwiftUI
    /// has to keep for every row.
    static let shared = ThumbnailCache()

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        let cache = Self.shared

        if let image = cache.image(for: url, size: size) {
            view.image = image
            return
        }

        // A picture that is being made is not asked for again. The view
        // is updated every time the window changes, and a list of a
        // hundred rows asked for a hundred pictures again and again:
        // the disk was busy making the same picture over and over while
        // the list was scrolled.
        //
        // The making of a picture takes sixteen milliseconds, and a
        // hundred of them that are asked for again is a second and a
        // half of the disk for nothing.
        let key = Self.shared.key(url, size: size)
        guard Self.shared.begin(key) else { return }

        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )

        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
            guard let thumbnail else { return }
            let image = thumbnail.nsImage
            Task { @MainActor in
                Self.shared.store(image, for: url, size: size)
                view.image = image
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    /// The state of the view.
    ///
    /// The pictures that are being made are kept in the cache and not
    /// here: the cache is shared by every row of the list, and a
    /// picture that one row is making is not asked for again by
    /// another row.
    final class Coordinator {}
}

/// The pictures of the files that are shown.
///
/// The cache holds a fixed number of pictures. The oldest one is
/// dropped when the cache is full.
@MainActor
final class ThumbnailCache {
    /// The number of pictures the cache holds.
    ///
    /// The cache is shared by every row of the list, and a list of a
    /// hundred groups has a hundred pictures in it. The cache holds
    /// enough of them that the pictures of the rows that are on the
    /// screen are not made again when the list is scrolled.
    private static let limit = 256

    /// The pictures, in the order they were made.
    private var images: [String: NSImage] = [:]

    /// The order the pictures were made in.
    private var order: [String] = []

    /// The pictures that are being made.
    ///
    /// A picture that is being made is not asked for again. The view is
    /// updated every time the window changes, and the ask would be made
    /// again and again for the same picture.
    private var pending: Set<String> = []

    /// The picture of a file, if it was made already.
    func image(for url: URL, size: CGSize) -> NSImage? {
        images[key(url, size: size)]
    }

    /// Says that a picture is being made.
    ///
    /// The answer is `false` when the picture is already being made,
    /// and the caller does not ask for it again.
    func begin(_ key: String) -> Bool {
        pending.insert(key).inserted
    }

    /// Keeps a picture.
    func store(_ image: NSImage, for url: URL, size: CGSize) {
        let key = key(url, size: size)

        if images[key] == nil {
            order.append(key)
        }

        images[key] = image
        pending.remove(key)

        while order.count > Self.limit {
            let oldest = order.removeFirst()
            images[oldest] = nil
        }
    }

    /// The key a picture is kept under.
    func key(_ url: URL, size: CGSize) -> String {
        "\(url.path)|\(Int(size.width))x\(Int(size.height))"
    }
}
