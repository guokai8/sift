import SwiftUI
import AppKit

/// The notifications the app sends to itself.
extension Notification.Name {
    /// The results of the app have changed.
    ///
    /// The number of duplicates in the menu of the status bar follows
    /// this.
    static let siftResultsChanged = Notification.Name("com.sift.resultsChanged")
}

/// The app.
///
/// The app is a regular windowed application: it shows the drives, the
/// duplicate groups and the files of the group that is focused.
@main
struct SiftApp: App {
    /// The state of the app.
    @StateObject private var model = AppModel()

    /// The application delegate, for the menu bar item.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// The watcher for the keys that act on the results.
    @StateObject private var keys = KeyWatcher()

    var body: some Scene {
        Window("Sift", id: "main") {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(model.colorScheme)
                .onAppear {
                    delegate.model = model
                    delegate.reloadHistory()
                    keys.start(model: model)

                    // The window is put on a screen that is there, and
                    // the size the user gave it is remembered.
                    //
                    // This is done here and not when the app has
                    // finished launching: the window of a scene of
                    // SwiftUI does not exist at that moment, and a
                    // window that cannot be found cannot be put
                    // anywhere or measured.
                    delegate.placeWindowOnAVisibleScreen()

                    if CommandLine.arguments.contains("--open-settings") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                            if let menu = NSApp.mainMenu, let item = Self.findSettings(menu) {
                                print("SETTINGS-ITEM \(item.title) action=\(String(describing: item.action))")
                                if let a = item.action { NSApp.sendAction(a, to: item.target, from: item) }
                            }
                        }
                    }
                }
        }
        .defaultSize(width: AppDelegate.defaultWindowWidth, height: AppDelegate.defaultWindowHeight)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}

            CommandMenu("Scan") {
                Button("Scan Now") {
                    Task { await model.startScan() }
                }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.isScanning)

                Button("Stop Scan") {
                    Task { await model.cancelScan() }
                }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isScanning)

                Divider()

                Button("Scan Other Folders…") { model.chooseFoldersToScan() }
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(model.isScanning)

                Button("Scan Other Drives…") { model.isDriveChooserVisible = true }
                    .disabled(model.isScanning)

                Divider()

                Button("Run the Cleanup in the Rules File") {
                    Task { await model.runTheRecipe() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!model.hasRecipe || model.isScanning)

                Divider()

                Button("Select All Duplicates") {
                    Task { await model.selectAll() }
                }
                    .keyboardShortcut("a", modifiers: [.command, .shift])

                Button("Select Every Copy") {
                    Task { await model.selectEverything() }
                }
                    .keyboardShortcut("a", modifiers: [.command, .option])
                    .help("Pick every copy, the keepers included. For looking at the files, not for moving them.")

                Button("Deselect All") { model.deselectAll() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }

            CommandMenu("Go") {
                Button("Reveal Selected in Finder") {
                    revealSelected()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model.selectedPaths.isEmpty)

                Button("Open Containing Folder") {
                    model.openContainingFolder()
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(model.focusedMember == nil && model.selectedPaths.isEmpty)

                Button("Copy Path") {
                    copySelectedPath()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model.selectedPaths.isEmpty)

                Divider()

                Button(model.isHistoryVisible ? "Hide History" : "Show History") {
                    model.isHistoryVisible.toggle()
                    if model.isHistoryVisible {
                        Task { await model.reloadHistory() }
                    }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }

            // The move to the Trash can be undone. The undo is the
            // system's own, so that the user expects the same thing
            // from it as from the undo of a text field.
            CommandGroup(replacing: .undoRedo) {
                Button("Undo Move to Trash") {
                    Task { await model.undoTheLastMove() }
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(model.lastMovedOperation == nil)

                Button("Redo Move to Trash") {
                    Task { await model.redoTheLastMove() }
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(model.lastRedoneOperation == nil)
            }

            // The space bar opens the Quick Look panel, and closes it
            // again. The panel itself takes the escape key.
            //
            // The shortcut is on the list itself, and not in the menu:
            // a menu key equivalent of the space bar would swallow the
            // space bar of the filter field, and the user types there.
            CommandGroup(after: .pasteboard) {
                Button("Quick Look") {
                    model.toggleQuickLook()
                }
            }

            // The help of the app. The system's own help item is
            // replaced, so that it opens the window of the app instead
            // of looking for a file of the disk.
            CommandGroup(replacing: .help) {
                Button("Sift Help") {
                    showHelp()
                }

                Divider()

                Button("Report an Issue") {
                    showSupport()
                }
            }
        }

        // The settings of the app. The system opens this window with the
        // command key and the comma, and the menu item for it is the
        // system's own.
        Settings {
            SettingsView()
                .environmentObject(model)
                .preferredColorScheme(model.colorScheme)
        }
    }

    /// Opens the help of the app.
    private func showHelp() {
        delegate.showHelp()
    }

    /// Opens the place where an issue can be reported.
    ///
    /// The address is a constant of the app, and it is here so that it
    /// is one number and not many.
    private func showSupport() {
        let url = URL(string: "https://github.com/guokai8/sift/issues")!

        NSWorkspace.shared.open(url)
    }

    /// Finds the system's own settings item in the menu.
    private static func findSettings(_ menu: NSMenu) -> NSMenuItem? {
        for index in 0..<menu.numberOfItems {
            guard let item = menu.item(at: index) else { continue }
            if item.title.contains("Settings") || item.title.contains("Preferences") { return item }
            if let sub = item.submenu, let found = findSettings(sub) { return found }
        }
        return nil
    }

    /// Shows the first selected file in Finder.
    private func revealSelected() {
        guard let path = model.selectedPaths.sorted().first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Copies the path of the first selected file.
    private func copySelectedPath() {
        guard let path = model.selectedPaths.sorted().first else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}

/// The delegate, for the menu bar item.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The width the window opens at.
    ///
    /// The window is a work window and not a reading window: it shows a
    /// list of groups and a list of files, and the lists do not need the
    /// width of the screen. A window that fills a big screen leaves the
    /// files too far apart to be read as a list.
    ///
    /// The width is a share of the screen and not a number of points.
    /// A number of points that is right on a small screen is a third of
    /// a big one, and a third of a big screen is still a wide window
    /// that reads as if it were full.
    static let defaultWindowWidth: CGFloat = 900

    /// The height the window opens at.
    static let defaultWindowHeight: CGFloat = 620

    /// The state of the app.
    var model: AppModel?

    /// The menu bar item.
    private var statusItem: NSStatusItem?

    /// The window of the help.
    ///
    /// The window is made by hand and not by a scene of the app: a
    /// scene is opened by the system and cannot be opened by the app,
    /// and the Help menu has to open it.
    private var helpWindow: NSWindow?

    /// The watcher that writes down the size of the window.
    private var windowObserver: NSObjectProtocol?

    /// The window of the app.
    ///
    /// The window is kept so that its size can be written down when
    /// the app is closed. At that moment the window is not the key
    /// window of the app and it does not say that it is visible, and
    /// a window that cannot be found cannot be measured.
    private var mainWindow: NSWindow?

    /// The service the Finder offers on a folder.
    private var servicesProvider: ServicesProvider?

    /// The task that writes down the size of the window.
    ///
    /// Only one is alive at a time: a resize that is still going on
    /// replaces the one before it.
    private var resizeTask: Task<Void, Never>?

    /// Writes down the size of the window when the app is closed.
    ///
    /// The size is written down when the window is resized and when
    /// the app is closed. The last write is the one that counts: a
    /// window that was resized and then closed without the size being
    /// written down would open at the wrong size the next time.
    ///
    /// The notification of the app kit is used and not the method of
    /// the delegate: the app of SwiftUI takes the ending of the app
    /// into its own hands, and the method of the delegate is not
    /// called when the app is closed.
    private func watchTheEndOfTheApp() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rememberTheSizeOfTheWindow()
            }
        }
    }

    /// Writes down the size of the window, when there is one to write
    /// down.
    private func rememberTheSizeOfTheWindow() {
        let window = mainWindow
            ?? NSApp.keyWindow
            ?? NSApp.windows.first(where: { $0.isVisible })
            ?? NSApp.windows.first(where: { $0.contentViewController != nil })

        guard let window else { return }

        rememberWindowSize(window)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        watchTheEndOfTheApp()

        registerTheFinderService()

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(
            systemSymbolName: "doc.on.doc",
            accessibilityDescription: "Sift"
        )
        item.menu = menu()
        statusItem = item

        // The number in the menu follows the results of the app.
        NotificationCenter.default.addObserver(
            forName: .siftResultsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateStatusCount()
            }
        }

        // A tool may ask the window to move. The request comes as a
        // notification, so that no scripting permission is needed.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.sift.moveWindow"),
            object: nil,
            queue: .main
        ) { notification in
            let info = notification.userInfo ?? [:]
            let x = info["x"] as? Double ?? 0
            let y = info["y"] as? Double ?? 0
            Task { @MainActor in
                guard let window = NSApp.windows.first(where: { $0.isVisible }) else { return }
                window.setFrameOrigin(NSPoint(x: x, y: y))
            }
        }
    }

    /// Registers the service the Finder offers on a folder.
    ///
    /// The Finder asks the app for the service through the app kit, and
    /// the system is told that the service is there so that the Finder
    /// knows about it. The service is registered here and not earlier:
    /// a request can come at once, and the app has to be ready for it.
    private func registerTheFinderService() {
        let provider = ServicesProvider()
        provider.delegate = self
        servicesProvider = provider

        NSApp.servicesProvider = provider
        NSUpdateDynamicServices()
    }

    /// Scans the folders the Finder asked about.
    ///
    /// The window is brought to the front as well, so that the user
    /// sees the results of the scan that was asked for.
    func scanFolders(_ folders: [URL]) {
        guard let model else { return }

        Task { @MainActor in
            await model.scanFolders(folders)
        }
    }

    /// Puts the window where the user left it, and makes it fit.
    ///
    /// The size and the place of the window are the ones the user gave
    /// it, and the app writes them down itself. SwiftUI does not give
    /// the window back the size it had when the app was closed: the
    /// window opens at the size the app asks for, and the size the
    /// user chose is gone. The app therefore keeps its own book of the
    /// size, and puts the window back at it.
    ///
    /// A Mac with two screens remembers where the window was, and a
    /// screen that is gone leaves the window where nobody can see it.
    /// A window that hangs over the edge of the screen cannot be moved
    /// with the mouse, and a window that is bigger than the screen it
    /// is on does not fit. Both are put right.
    func placeWindowOnAVisibleScreen() {
        // The window of a scene of SwiftUI is made by the system, and
        // it is not there the moment the view appears. The window is
        // looked for again a moment later: a window that cannot be
        // found cannot be put anywhere, and the size the user chose
        // would never be written down.
        guard let window = AppDelegate.mainWindowOfTheApp() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.placeWindowOnAVisibleScreen()
            }
            return
        }

        placeWindowOnAVisibleScreen(window)
    }

    /// The window of the app.
    ///
    /// The window of a scene of SwiftUI has the name of the scene, and
    /// the scene of the app is called "Sift". A window that is not
    /// visible yet is not taken, because a window that is not visible
    /// is a window that is not on a screen.
    static func mainWindowOfTheApp() -> NSWindow? {
        NSApp.windows.first(where: { $0.isVisible && $0.title == "Sift" })
            ?? NSApp.windows.first(where: { $0.title == "Sift" })
            ?? NSApp.windows.first(where: { $0.isVisible })
    }

    func placeWindowOnAVisibleScreen(_ window: NSWindow) {
        let screens = NSScreen.screens

        guard !screens.isEmpty else { return }

        // The size the user gives the window is remembered. The
        // watcher is put up before the window is put in its place, so
        // that the resize that is about to happen is caught as well: a
        // window that was made to fit a small screen must not push
        // that smaller size into the place where the user's own size
        // is kept.
        watchWindowSize(window)
        mainWindow = window

        let frame = window.frame

        // The screen the window is on, or the first one when it is on
        // none of them.
        let screen = screens.first { $0.visibleFrame.intersects(frame) } ?? screens[0]
        let visible = screen.visibleFrame

        // The window is made smaller than the screen, with a little
        // room around it so that the edge of the window can be grabbed.
        let margin: CGFloat = 24
        let maxWidth = max(visible.width - margin * 2, 480)
        let maxHeight = max(visible.height - margin * 2, 320)

        // The size the user chose, when there is one. A window that
        // the user has never sized opens at a share of the screen.
        let wanted = AppDelegate.windowSize(for: visible)

        var newFrame = frame
        newFrame.size = CGSize(
            width: min(wanted.width, maxWidth),
            height: min(wanted.height, maxHeight)
        )

        // The window is only moved when it does not fit where it is.
        // The place the user gave the window is kept, and a window
        // that is on a screen that is gone is put in the middle of the
        // screen that is there.
        let fits = visible.contains(CGPoint(x: frame.midX, y: frame.midY))

        if !fits {
            newFrame.origin.x = visible.midX - newFrame.width / 2
            newFrame.origin.y = visible.midY - newFrame.height / 2
        }

        // The size the window opens at is written down at once. The
        // window was not resized by the user, but this is the size it
        // opens at, and it has to be kept so that the window opens at
        // the same size the next time.
        //
        // The size the user chose is written down, and not the size
        // the window was made to fit the screen. A window that was
        // made smaller to fit a small screen must not push that
        // smaller size into the place where the user's own size is
        // kept: the user's size is used again the next time the app
        // is opened on a screen that can hold it.
        AppDelegate.rememberWindowSize(AppDelegate.chosenWindowSize(for: visible))

        // The layout of SwiftUI asks the window to be as big as the
        // panels inside it want to be, and it does that after the
        // window has been put in its place. The size the user chose is
        // put back once the layout has settled, and the content is
        // told the size it has to fit into.
        holdWindowSize(window, wanted: wanted, max: NSSize(width: maxWidth, height: maxHeight))

        guard newFrame.size != frame.size || newFrame.origin != frame.origin else { return }

        window.setFrame(newFrame, display: true)
    }
    /// Holds the window at the size the user chose.
    ///
    /// The layout of SwiftUI goes on after the window has been put in
    /// its place, and it makes the window as big as the panels inside
    /// it want to be. The size the user chose is put back a few times
    /// while the layout settles, and the content is told the size it
    /// has to fit into so that the layout does not throw it out.
    private func holdWindowSize(_ window: NSWindow, wanted: CGSize, max: NSSize) {
        window.contentMinSize = NSSize(width: wanted.width, height: wanted.height)
        window.contentMaxSize = max

        // The layout of SwiftUI settles over a few moments, and each
        // of them can throw the size out. The size is put back a few
        // times, and the last one is after the layout has settled.
        for step in 1...6 {
            let delay = 0.2 * Double(step)
            let size = wanted

            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let frame = window.frame

                guard abs(frame.width - size.width) > 1 || abs(frame.height - size.height) > 1 else { return }

                var fixed = frame
                fixed.size = size
                window.setFrame(fixed, display: true)
            }
        }
    }

    /// Remembers the size the user gives the window.
    ///
    /// The size is written down when the window has come to rest, and
    /// not while it is being dragged: a window that is dragged is
    /// written down a hundred times, and the size that is written down
    /// in the middle of a drag is a size that was never chosen.
    ///
    /// The end of a live resize is not enough on its own. It only
    /// fires when the user drags the edge of the window by hand, and a
    /// window that the system resized, or that the app resized, never
    /// fires it. The resize itself is therefore watched as well, and
    /// the size is written down a moment after the window has come to
    /// rest.
    private func watchWindowSize(_ window: NSWindow) {
        guard windowObserver == nil else { return }

        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] notification in
            guard let resized = notification.object as? NSWindow else { return }

            Task { @MainActor in
                self?.rememberWindowSizeLater(resized)
            }
        }
    }

    /// Remembers the size of the window.
    ///
    /// The watcher is put up here and not in the app, so that a test
    /// can put it up on a window of its own.
    func watchWindowSizeForTesting(_ window: NSWindow) {
        watchWindowSize(window)
    }

    /// Writes down the size of the window, a moment later.
    ///
    /// The moment later is there so that a resize that is still going
    /// on is not measured in the middle of it.
    private func rememberWindowSizeLater(_ window: NSWindow) {
        resizeTask?.cancel()

        resizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.rememberWindowSize(window)
        }
    }

    /// Writes down the size of the window.
    private func rememberWindowSize(_ window: NSWindow) {
        AppDelegate.rememberWindowSize(window.frame.size)
    }

    /// Writes down the size of the window.
    ///
    /// A size that is too small is not a size the user chose: it is a
    /// window that was squashed, and it is not written down.
    static func rememberWindowSize(_ size: CGSize) {
        guard size.width >= 320, size.height >= 240 else { return }

        UserDefaults.standard.set(Double(size.width), forKey: PreferenceKey.windowWidth)
        UserDefaults.standard.set(Double(size.height), forKey: PreferenceKey.windowHeight)
    }

    /// The size the user chose, without the screen in the way.
    ///
    /// The size the user chose is kept as it is, even when the screen
    /// it is put on is too small for it. The window is made to fit the
    /// screen when it opens, but the size the user chose is not lost by
    /// that, and it is used again on a screen that can hold it.
    ///
    /// A window that the user has never sized opens at a share of the
    /// screen.
    static func chosenWindowSize(for visible: CGRect) -> CGSize {
        let chosenWidth = UserDefaults.standard.double(forKey: PreferenceKey.windowWidth)
        let chosenHeight = UserDefaults.standard.double(forKey: PreferenceKey.windowHeight)

        guard chosenWidth > 0, chosenHeight > 0 else {
            let wanted = AppDelegate.openingSize(for: visible)
            return CGSize(width: wanted.width, height: wanted.height)
        }

        return CGSize(width: chosenWidth, height: chosenHeight)
    }

    /// The size the window opens at, on a screen of the given size.
    ///
    /// The size the user chose is kept, as long as it fits on the
    /// screen. A window that the user made wide stays wide, and a
    /// window that does not fit on the screen it is on is made to fit.
    ///
    /// A window that the user never sized opens at a share of the
    /// screen: two thirds of the width and two thirds of the height,
    /// and not more than the size the window is meant to have. A window
    /// that is two thirds of the screen is big enough to work in and
    /// small enough to see the desktop around it.
    static func windowSize(for visible: CGRect) -> CGSize {
        // The window is made to fit the screen, with a little room
        // around it so that the edge of the window can be grabbed.
        let margin: CGFloat = 24
        let screenWidth = max(visible.width - margin * 2, 480)
        let screenHeight = max(visible.height - margin * 2, 320)

        let chosenWidth = UserDefaults.standard.double(forKey: PreferenceKey.windowWidth)
        let chosenHeight = UserDefaults.standard.double(forKey: PreferenceKey.windowHeight)

        guard chosenWidth > 0, chosenHeight > 0 else {
            let wanted = AppDelegate.openingSize(for: visible)
            return CGSize(
                width: min(screenWidth, wanted.width),
                height: min(screenHeight, wanted.height)
            )
        }

        return CGSize(
            width: min(CGFloat(chosenWidth), screenWidth),
            height: min(CGFloat(chosenHeight), screenHeight)
        )
    }


    /// The size the window opens at, on a screen of the given size.
    ///
    /// The size is a share of the screen: two thirds of the width and
    /// two thirds of the height, and not more than the size the window
    /// is meant to have. A window that is two thirds of the screen is
    /// big enough to work in and small enough to see the desktop
    /// around it.
    static func openingSize(for visible: CGRect) -> (width: CGFloat, height: CGFloat) {
        let width = min(visible.width * 0.62, AppDelegate.defaultWindowWidth)
        let height = min(visible.height * 0.68, AppDelegate.defaultWindowHeight)
        return (max(width, 640), max(height, 460))
    }

    /// The menu of the status item.
    ///
    /// The menu is made once and the item with the number of
    /// duplicates is kept, so that the number can be written into it
    /// when the scan finishes.
    private func menu() -> NSMenu {
        let menu = NSMenu()

        let count = NSMenuItem(title: String(localized: "No duplicates loaded"), action: nil, keyEquivalent: "")
        count.isEnabled = false
        count.tag = 1
        menu.addItem(count)

        menu.addItem(.separator())

        let scan = NSMenuItem(title: String(localized: "Scan Now"), action: #selector(scan), keyEquivalent: "")
        scan.target = self
        menu.addItem(scan)

        let reveal = NSMenuItem(title: String(localized: "Show Sift"), action: #selector(show), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: String(localized: "Quit"), action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        return menu
    }

    /// Writes the number of duplicates into the menu.
    ///
    /// The item says how many groups there are and how much space they
    /// take. A number that is not there yet says that nothing has been
    /// loaded, and not that there is nothing.
    func updateStatusCount() {
        guard let item = statusItem?.menu?.items.first(where: { $0.tag == 1 }) else { return }

        guard let model else {
            item.title = "No duplicates loaded"
            return
        }

        let groups = model.page.total
        guard groups > 0 else {
            item.title = model.hasScanned ? "No duplicates found" : "No duplicates loaded"
            return
        }

        let size = model.page.duplicateDataText
        item.title = "\(groups) duplicate groups · \(size) can be freed"
    }

    /// Starts a scan.
    @objc private func scan() {
        guard let model else { return }
        Task { await model.startScan() }
    }

    /// Brings the window to the front.
    ///
    /// The main window is brought to the front and not any window: the
    /// settings and the help are windows as well, and the one that
    /// happens to be first is not always the one the user wants.
    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)

        let main = NSApp.windows.first(where: { $0.title == "Sift" && !$0.isSheet })

        if let main {
            main.makeKeyAndOrderFront(nil)
            return
        }

        // The window is not there yet, and the app has to make it.
        NSApp.sendAction(Selector(("showWindow:" as NSObject).description), to: nil, from: nil)
    }

    /// Quits the app.
    @objc private func quit() {
        NSApp.terminate(nil)
    }

    /// Reads the operation log.
    func reloadHistory() {
        guard let model else { return }
        Task { await model.reloadHistory() }
    }

    /// Opens the help of the app.
    ///
    /// The window is made the first time it is asked for and kept, so
    /// that the help is never opened twice. A window that is already
    /// open is brought to the front.
    func showHelp() {
        NSApp.activate(ignoringOtherApps: true)

        if let helpWindow {
            helpWindow.makeKeyAndOrderFront(nil)
            return
        }

        guard let model else { return }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )

        window.title = "Sift Help"
        window.contentView = NSHostingView(rootView: HelpView().environmentObject(model))
        window.center()
        window.makeKeyAndOrderFront(nil)

        helpWindow = window
    }
}
