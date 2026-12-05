import SwiftUI
import AppKit

/// The folder browser.
///
/// A read-only view of a directory, the way Finder shows it, but only of
/// the directories the user has authorised. The listing is lazy: a
/// directory is read when it is opened, and never before.
struct FolderBrowserView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        // The browser belongs to the model, so that the sheet and the
        // window of the app show the same folder.
        BrowserBody(browser: model.browser)
    }
}

/// The browser, with its own state.
private struct BrowserBody: View {
    /// The state of the browser.
    @ObservedObject var browser: FolderBrowser

    var body: some View {
        VStack(spacing: 0) {
            browser.pathBar

            Divider()

            if browser.listing == nil {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: Design.emptySymbolSize))
                        .foregroundStyle(.tertiary)
                    Text("Pick a folder to look at")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if browser.entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder")
                        .font(.system(size: Design.emptySymbolSize))
                        .foregroundStyle(.tertiary)
                    Text("This folder is empty")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The list takes the selection, the way the list of the
                // Finder does: a click picks a folder, and the arrow
                // keys move the pick.
                //
                // The selection is the browser's own and not the list's
                // own, so that the sheet and the window of the app
                // show the same pick.
                List(selection: $browser.selectedPath) {
                    ForEach(browser.entries) { entry in
                        BrowserRow(entry: entry, browser: browser)
                            .tag(entry.path)
                    }
                }
                .listStyle(.inset)
                // The double click is on the list and not on the row: a
                // tap on the row takes the pick of the list away, and
                // the folder would not open at all.
                .onTapGesture(count: 2) {
                    Task { await browser.openSelectedFolder() }
                }
            }

            Divider()

            browser.footer
        }
    }
}

/// The state of the folder browser.
@MainActor
final class FolderBrowser: ObservableObject {
    /// The directory that is being shown.
    @Published private(set) var path: URL?

    /// The entries of the directory.
    @Published private(set) var entries: [BrowserEntry] = []

    /// The listing, as it was read.
    @Published private(set) var listing: DirectoryListing?

    /// The text the user is searching for.
    @Published var searchText = ""

    /// The order the entries are in.
    @Published var sort = BrowserSort.name

    /// Whether the order is reversed.
    @Published var isDescending = false

    /// The path the user is going back to.
    private var history: [URL] = []

    /// The folder that is picked.
    ///
    /// The pick is the browser's own and not the list's own, so that
    /// the sheet and the window of the app show the same pick, and so
    /// that the pick survives the list being drawn again.
    @Published var selectedPath: String?

    /// The bridge to the core.
    private let core = Core()

    /// The state of the app, set when the browser is shown.
    weak var model: AppModel?

    init() {
        // The core is opened on the task that opens the browser. The
        // opening is a call to the disk, and the window must not wait
        // for it.
        Task { await core.open() }
    }

    /// Whether there is somewhere to go back to.
    var canGoBack: Bool { !history.isEmpty }

    /// The path bar, which is also how the user goes up.
    ///
    /// The path is shown as the crumbs the system shows: one button for
    /// every part of the path, and the last one is the folder that is
    /// being looked at.
    var pathBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button {
                    Task { await self.goBack() }
                } label: {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(.plain)
                .disabled(!canGoBack)
                .help("Go back")
                .accessibilityLabel("Go back")

                Button {
                    Task { await self.goUp() }
                } label: {
                    Image(systemName: "chevron.up")
                }
                .buttonStyle(.plain)
                .disabled(path?.deletingLastPathComponent() == path)
                .help("Go to the folder above")
                .accessibilityLabel("Go to the folder above")

                Spacer(minLength: 4)

                Button {
                    self.openInFinder()
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain)
                .disabled(path == nil)
                .help("Open this folder in Finder")
                .accessibilityLabel("Open this folder in Finder")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            breadcrumb
        }
        .background(.bar)
    }

    /// The path, as a row of crumbs.
    private var breadcrumb: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(Array(self.crumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: Design.smallSize))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }

                    Button {
                        Task { await self.open(crumb.url) }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: crumb.symbol)
                                .font(.system(size: Design.smallSize))
                                .accessibilityHidden(true)
                            Text(crumb.name)
                                .font(.system(size: Design.smallSize))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(index == self.crumbs.count - 1 ? Color.primary : Color.accentColor)
                    .help(crumb.url.path)
                    .accessibilityLabel(crumb.name)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
    }

    /// The parts of the path that is shown.
    ///
    /// The home folder is shown by its own name and not by the tilde,
    /// because the tilde is a shell's word and not a Mac's.
    private var crumbs: [(name: String, url: URL, symbol: String)] {
        guard let path else { return [] }

        var parts: [(String, URL)] = [("/", URL(fileURLWithPath: "/"))]

        for component in path.pathComponents where component != "/" {
            let parent = parts[parts.count - 1].1.appendingPathComponent(component)
            parts.append((component, parent))
        }

        return parts.map { name, url in
            let isHome = url.path == NSHomeDirectory()
            let shown = isHome ? "Home" : name
            let symbol = name == "/" ? "internaldrive" : "folder"
            return (shown, url, symbol)
        }
    }

    /// The bar at the bottom of the browser.
    var footer: some View {
        HStack(spacing: 8) {
            Text(summary)
                .font(.system(size: Design.smallSize))
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                self.addToScan()
            } label: {
                Label("Add to Scan", systemImage: "plus.circle")
                    .font(.system(size: Design.smallSize))
            }
            .disabled(path == nil)
            .help(selectedFolder == nil
                ? "Add this folder to the folders that will be scanned"
                : "Add \(selectedFolder!.lastPathComponent) to the folders that will be scanned")
            Menu {
                Picker("Order", selection: sortBinding) {                    ForEach(BrowserSort.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
                .pickerStyle(.inline)

                Button {
                    Task { await self.setDescending(!self.isDescending) }
                } label: {
                    Label(
                        self.isDescending ? "Smallest First" : "Largest First",
                        systemImage: self.isDescending ? "arrow.up" : "arrow.down"
                    )
                }
            } label: {
                Label(self.sort.title, systemImage: "arrow.up.arrow.down")
                    .font(.system(size: Design.smallSize))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(path == nil)
            .help("Change the order the entries are in")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The order the entries are in, bound to the browser.
    private var sortBinding: Binding<BrowserSort> {
        Binding(
            get: { self.sort },
            set: { order in Task { await self.setSort(order) } }
        )
    }

    /// The summary of what is in the folder.
    private var summary: String {
        guard let listing else { return "" }
        return "\(listing.files) files · \(listing.directories) folders"
    }

    /// Shows a directory.
    func open(_ url: URL) async {
        await read(url, record: true)
    }

    /// Shows a directory without recording it in the history.
    ///
    /// The place the app is looking at is not a place the user walked
    /// to, so it does not go on the back stack.
    func show(_ url: URL) async {
        await read(url, record: false)
    }

    /// Goes back to the folder that was shown before.
    func goBack() async {
        guard let previous = history.popLast() else { return }
        await read(previous, record: false)
    }

    /// Goes to the folder above.
    func goUp() async {
        guard let current = path else { return }
        let parent = current.deletingLastPathComponent().standardizedFileURL
        guard parent != current else { return }
        await read(parent, record: true)
    }

    /// Reads a directory and shows it.
    ///
    /// The reading is done on the task of the core, and the window is
    /// free while it happens.
    private func read(_ url: URL, record: Bool) async {
        guard let answer = try? await core.call([
            "command": "list_directory",
            "path": url.path,
            "sort": sort.rawValue,
            "descending": isDescending,
        ]), let listing = DirectoryListing.read(answer) else {
            return
        }

        if record, let current = path {
            history.append(current)
        }

        path = url
        self.listing = listing
        entries = filtered(listing.entries)

        // The pick is of the folder that was shown, and the folder
        // that is shown is a different one now. The pick is dropped, so
        // that the pick of the old folder does not stay on the screen.
        selectedPath = nil
    }

    /// Reads the listing again with the current order.
    func refresh() async {
        guard let path else { return }
        await read(path, record: false)
    }

    /// Changes the order the entries are in.
    ///
    /// The listing is read again, because the order is the core's work
    /// and not the window's: the core knows the size of a file and the
    /// kind it is, and the window does not.
    func setSort(_ order: BrowserSort) async {
        guard order != sort else { return }
        sort = order
        await refresh()
    }

    /// Turns the order of the entries over.
    func setDescending(_ descending: Bool) async {
        guard descending != isDescending else { return }
        isDescending = descending
        await refresh()
    }

    /// The entries that match the search.
    private func filtered(_ all: [BrowserEntry]) -> [BrowserEntry] {
        let text = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !text.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(text) }
    }

    /// The folder that is picked, if a folder is picked.
    ///
    /// The pick is a folder and not a file: the browser is there to
    /// look at folders.
    var selectedFolder: URL? {
        guard let selectedPath else { return nil }
        guard let entry = entries.first(where: { $0.path == selectedPath }) else { return nil }
        guard entry.isDirectory else { return nil }
        return URL(fileURLWithPath: entry.path)
    }

    /// Opens the folder that is picked.
    ///
    /// A file that is picked is not opened: the browser is there to
    /// look at folders.
    func openSelectedFolder() async {
        guard let folder = selectedFolder else { return }
        await open(folder)
    }

    /// Adds the folder that is being shown to the folders that will be
    /// scanned.
    ///
    /// The folder that is picked is added when there is one, and the
    /// folder that is shown is added when there is not.
    ///
    /// The folder is not scanned until the user starts a scan.
    private func addToScan() {
        guard let folder = selectedFolder ?? path else { return }
        model?.addFolderToScan(folder)
    }

    /// Opens the folder in Finder.
    private func openInFinder() {
        guard let path else { return }
        NSWorkspace.shared.activateFileViewerSelecting([path])
    }
}

/// The order the entries of a folder are in.
enum BrowserSort: String, CaseIterable {
    case name
    case size
    case modified
    case kind

    /// The name shown for the order.
    var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .size: return String(localized: "Size")
        case .modified: return String(localized: "Date")
        case .kind: return String(localized: "Kind")
        }
    }
}

/// One entry of a folder listing.
struct BrowserEntry: Identifiable {
    /// The path identifies the entry.
    var id: String { path }

    /// The path of the entry.
    var path: String
    /// The name of the entry.
    var name: String
    /// Whether the entry is a directory.
    var isDirectory: Bool
    /// The logical size, for a file.
    var size: UInt64
    /// The modification time.
    var modified: Int64

    /// The size, as a string.
    var sizeText: String {
        SizeText.string(fromByteCount: Int64(size))
    }

    /// The modification date.
    var modifiedDate: Date {
        Date(timeIntervalSince1970: TimeInterval(modified))
    }
}

/// A directory listing, as the core answers it.
struct DirectoryListing {
    /// The directory that was listed.
    var path: String
    /// The entries.
    var entries: [BrowserEntry]
    /// The number of files directly in the directory.
    var files: Int
    /// The number of directories directly in the directory.
    var directories: Int

    /// Reads a listing out of the core's answer.
    static func read(_ answer: Data) -> DirectoryListing? {
        guard let dictionary = try? coreObject(answer) else { return nil }

        let entries = (dictionary["entries"] as? [[String: Any]] ?? []).compactMap { raw -> BrowserEntry? in
            guard let path = raw["path"] as? String, let name = raw["name"] as? String else {
                return nil
            }
            return BrowserEntry(
                path: path,
                name: name,
                isDirectory: (raw["kind"] as? String) == "Directory",
                size: (raw["size"] as? NSNumber)?.uint64Value ?? 0,
                modified: (raw["modified"] as? NSNumber)?.int64Value ?? 0
            )
        }

        return DirectoryListing(
            path: dictionary["path"] as? String ?? "",
            entries: entries,
            files: (dictionary["files"] as? NSNumber)?.intValue ?? 0,
            directories: (dictionary["directories"] as? NSNumber)?.intValue ?? 0
        )
    }
}

/// A row of the folder browser.
struct BrowserRow: View {
    /// The entry the row shows.
    var entry: BrowserEntry

    /// The state of the browser.
    @ObservedObject var browser: FolderBrowser

    /// Whether the row is the one that is picked.
    private var isSelected: Bool {
        browser.selectedPath == entry.path
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.isDirectory ? "folder" : "doc")
                .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                .frame(width: 18)

            Text(entry.name)
                .font(.system(size: Design.bodySize))
                .lineLimit(1)

            Spacer(minLength: 4)

            if !entry.isDirectory {
                Text(entry.sizeText)
                    .font(.system(size: Design.smallSize))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            if entry.isDirectory {
                Button("Open in Browser") {
                    Task { await browser.open(URL(fileURLWithPath: entry.path)) }
                }
            }
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.path, forType: .string)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.name)
        .accessibilityValue(entry.isDirectory ? "Folder" : "File")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(entry.isDirectory ? "Press to open this folder" : "")
    }
}
