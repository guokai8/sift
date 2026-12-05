import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The main window.
///
/// Three panels: the drives and folders on the left, the duplicate groups
/// in the middle, and the files of the focused group on the right. The
/// folder browser is a panel of its own, which is opened on the side.
struct ContentView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The widths of the panels of the window.
    @StateObject private var panelWidths = PanelWidths()

    /// Whether the window is over a dragged folder.
    @State private var isDropTargeted = false

    /// The panels that are shown, in the order they stand in.
    ///
    /// The order is the order of the row, and it changes when a panel
    /// is shown or hidden.
    private var visiblePanels: [WindowPanel] {
        var panels: [WindowPanel] = []

        if model.isFolderVisible { panels.append(.sidebar) }
        if model.isBrowserVisible { panels.append(.browser) }
        if model.isHistoryVisible { panels.append(.history) }
        panels.append(.results)
        if model.isPreviewVisible { panels.append(.preview) }

        return panels
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if isFirstRun {
                    FirstRunView()
                } else {
                    // The split view has a divider between every pair
                    // of panels, and the user drags them. The panels
                    // have no upper bound on their width, so that any
                    // panel can be made as wide as the window allows.
                    //
                    // The observer watches the panels and writes down
                    // their widths, and puts them back when the window
                    // is opened again.
                    HSplitView {
                        if model.isFolderVisible {
                            sidebar
                                .frame(
                                    minWidth: WindowPanel.sidebar.minimumWidth,
                                    idealWidth: panelWidths.width(of: .sidebar),
                                    maxWidth: .infinity
                                )
                        }

                        if model.isBrowserVisible {
                            browserPane
                                .frame(
                                    minWidth: WindowPanel.browser.minimumWidth,
                                    idealWidth: panelWidths.width(of: .browser),
                                    maxWidth: .infinity
                                )
                        }

                        if model.isHistoryVisible {
                            historyPane
                                .frame(
                                    minWidth: WindowPanel.history.minimumWidth,
                                    idealWidth: panelWidths.width(of: .history),
                                    maxWidth: .infinity
                                )
                        }

                        results
                            .frame(
                                minWidth: WindowPanel.results.minimumWidth,
                                idealWidth: panelWidths.width(of: .results),
                                maxWidth: .infinity
                            )

                        if model.isPreviewVisible {
                            preview
                                .frame(
                                    minWidth: WindowPanel.preview.minimumWidth,
                                    idealWidth: panelWidths.width(of: .preview),
                                    maxWidth: .infinity
                                )
                        }
                    }
                    .overlay(
                        SplitWidthObserver(
                            panels: visiblePanels,
                            widths: panelWidths
                        )
                    )
                }
            }
            .frame(minWidth: 700, minHeight: 420)
        }
        .frame(minWidth: 700, minHeight: 460)
        .toolbar {
            // The first run has its own screen and its own controls,
            // so the toolbar would say the same thing twice.
            if !isFirstRun {
                toolbar
            }
        }
        .sheet(item: $errorSheet) { message in
            ErrorSheet(message: message.message)
        }
        .sheet(isPresented: $model.isNewTagPromptShowing) {
            NewTagSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.isDriveChooserVisible) {
            DriveChooserSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.isPermissionPromptShowing) {
            CleanupPermissionSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.isSimilarSheetShowing) {
            SimilarImagesSheet()
                .environmentObject(model)
        }
        .sheet(isPresented: $model.isEmptyFoldersSheetShowing) {
            EmptyFoldersSheet()
                .environmentObject(model)
        }
        .confirmationDialog(
            "Move to the Trash?",
            isPresented: $model.isTrashConfirmationPending,
            titleVisibility: .visible
        ) {
            Button(trashActionTitle, role: .destructive) {
                model.confirmTrashMove()
            }
            Button("Cancel", role: .cancel) {
                model.cancelTrashMove()
            }
        } message: {
            Text(trashConfirmationMessage)
        }
        .onChange(of: model.lastError) { error in
            guard let error else { return }
            errorSheet = ErrorMessage(message: error)
            // The error is shown once. The model's copy is cleared, so
            // that the same error is not shown again by the next change.
            model.lastError = nil
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            addDroppedFolders(providers)
        }
        .overlay {
            if isDropTargeted {
                DropOverlay()
            }
        }
    }

    /// The error that is being shown, if any.
    @State private var errorSheet: ErrorMessage?

    /// The name of the button that moves the files to the Trash.
    ///
    /// The number of files is said in words and not in digits, so that
    /// the button reads the way a button is read.
    private var trashActionTitle: String {
        let count = model.selectedCount
        return count == 1 ? "Move 1 File to Trash" : "Move \(count) Files to Trash"
    }

    /// The line under the question.
    ///
    /// The line says how much space is freed and that the files can be
    /// put back, and it says that the keeper of every group stays where
    /// it is.
    private var trashConfirmationMessage: String {
        let size = model.selectedSizeText
        var parts: [String] = []

        if !size.isEmpty {
            parts.append("\(size) will be freed.")
        }

        parts.append("The keeper of every group stays where it is.")
        parts.append("The files go to the Trash, where they can be put back.")

        return parts.joined(separator: " ")
    }

    /// Whether the window shows the first-run state.
    ///
    /// The first run is a screen of its own: the app introduces itself
    /// and the user says where to look. The three panels are only shown
    /// once there is something to show in them.
    private var isFirstRun: Bool {
        !model.hasScanned && !model.isScanning
    }

    /// The toolbar.
    ///
    /// The place the app is looking at and the way to scan another one
    /// are in the toolbar, and not in a bar of their own above the
    /// panels. A bar of their own left a wide gap between the name of
    /// the place and the buttons at the end of it.
    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        // The three panels of the window, each with its own button.
        //
        // The buttons show their symbol and not their name: a window
        // that is not wide has no room for the names, and the symbols
        // are the ones the system uses for the same thing.
        ToolbarItemGroup(placement: .navigation) {
            Button {
                model.isFolderVisible.toggle()
            } label: {
                Label("Sidebar", systemImage: "sidebar.left")
                    .labelStyle(.iconOnly)
            }
            .help("Show or hide the sidebar")

            Button {
                model.isPreviewVisible.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
                    .labelStyle(.iconOnly)
            }
            .help("Show or hide the inspector")

            Button {
                model.isBrowserVisible.toggle()
            } label: {
                Label("Browse", systemImage: "folder")
                    .labelStyle(.iconOnly)
            }
            .help("Show or hide the folder browser")
        }

        // The place the app is looking at. The button carries the symbol
        // of the place and its name, and opens the list of the places
        // there are.
        //
        // The button stands right after the three that open and close
        // the panels, and not in the middle of the bar. The middle of
        // the bar is where the things that act on the results are, and
        // a button that is in the middle of the bar is the one the eye
        // goes to first.
        ToolbarItem(placement: .navigation) {
            LocationMenuButton()
                .environmentObject(model)
        }

        // The way the results are shown: one group at a time, or in
        // buckets that can be picked and cleared in bulk.
        ToolbarItem {
            Picker("Mode", selection: modeBinding) {
                ForEach(ResultsMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Show the duplicates one by one, or grouped so you can clear them in bulk")
        }

        ToolbarItem {
            Menu {
                Button {
                    Task { await model.selectAll() }
                } label: {
                    Label("Select All Duplicates", systemImage: "checkmark.circle")
                }
                .disabled(model.resultsMode == .organize ? model.bucketPage.buckets.isEmpty : model.page.groups.isEmpty)

                Button {
                    Task { await model.selectEverything() }
                } label: {
                    Label("Select Every Copy", systemImage: "square.stack.3d.up")
                }
                .disabled(model.resultsMode == .organize ? model.bucketPage.buckets.isEmpty : model.page.groups.isEmpty)
                .help("Pick every copy, the keepers included. For looking at the files, not for moving them.")

                Button {
                    model.invertSelection()
                } label: {
                    Label("Invert Selection", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.resultsMode == .organize ? model.bucketPage.buckets.isEmpty : model.page.groups.isEmpty)

                Divider()
                Button {
                    model.deselectAll()
                } label: {
                    Label("Deselect All", systemImage: "xmark.circle")
                }
                .disabled(model.selectedCount == 0)
            } label: {
                Label("Select", systemImage: "checkmark.circle")
                    .labelStyle(.iconOnly)
            }
            .disabled(model.resultsMode == .organize ? model.bucketPage.buckets.isEmpty : model.page.groups.isEmpty)
            .help("Choose which files are to be moved")
        }

        // The rules that choose which copy is kept. The rule is a
        // default: a group whose keeper was chosen by hand keeps it.
        ToolbarItem {
            Menu {
                ForEach(KeeperRule.allCases) { rule in
                    Button {
                        Task { await model.smartSelect(rule) }
                    } label: {
                        Label(rule.title, systemImage: "crown")
                    }
                }
            } label: {
                Label("Keep", systemImage: "crown")
                    .labelStyle(.iconOnly)
            }
            .help("Pick the files to move by the rule that chooses the copy to keep")
            .disabled(model.page.groups.isEmpty || model.isScanning)
        }

        // The tags of the picked files and the order of the groups.
        //
        // The two live in one menu, because the toolbar of a window
        // holds a limited number of buttons and the two are used far
        // less often than the ones that are next to them.
        ToolbarItem {
            Menu {
                // The other places to scan. The arrow that used to
                // stand next to the scan button is gone, and the two
                // things it held are here.
                Button {
                    model.chooseFoldersToScan()
                } label: {
                    Label("Scan Other Folders…", systemImage: "folder.badge.plus")
                }
                .disabled(model.isScanning)

                Button {
                    model.isDriveChooserVisible = true
                } label: {
                    Label("Scan Other Drives…", systemImage: "internaldrive")
                }
                .disabled(model.isScanning)

                Divider()

                Menu {
                    ForEach(model.knownTagNames, id: \.self) { name in
                        Button {
                            model.addTags([name], to: model.selectedFilePaths)
                        } label: {
                            Label(name, systemImage: "circle.fill")
                                .foregroundStyle(TagColor.color(for: name))
                        }
                    }
                    Divider()
                    Button {
                        model.askForNewTag(on: model.selectedFilePaths)
                    } label: {
                        Label("New Tag…", systemImage: "tag.badge.plus")
                    }
                    .disabled(model.selectedCount == 0)
                    Divider()
                    Button("Remove All Tags") {
                        model.removeTags(model.knownTagNames, from: model.selectedFilePaths)
                    }
                    .disabled(model.selectedCount == 0)
                } label: {
                    Label("Tag", systemImage: "tag")
                }
                .disabled(model.selectedCount == 0)

                Menu {
                    ForEach(GroupSort.allCases) { sort in
                        Button {
                            Task { await model.setGroupSort(sort) }
                        } label: {
                            Label(sort.title, systemImage: "arrow.up.arrow.down")
                        }
                    }

                    Divider()

                    Button {
                        let descending = !model.preferences.groupSortDescending
                        Task { await model.setGroupSortDescending(descending) }
                    } label: {
                        Label(
                            model.preferences.groupSortDescending ? "Smallest First" : "Largest First",
                            systemImage: model.preferences.groupSortDescending
                                ? "arrow.up" : "arrow.down"
                        )
                    }
                    .disabled(!model.preferences.groupSort.canReverse)
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }

                Divider()

                Button {
                    Task { await model.selectOlderVersions() }
                } label: {
                    Label("Remove Older Versions", systemImage: "clock.badge.minus")
                }
                .disabled(model.page.total == 0 || model.isScanning)
                .help("Keep the newest copy of every group and pick the older ones")

                Divider()

                Button {
                    Task { await model.findSimilarImages() }
                } label: {
                    Label("Find Similar Pictures", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(model.page.total == 0 || model.isScanning)
                .help("Find the pictures that look the same but are not the same file")

                Button {
                    Task { await model.findEmptyFolders() }
                } label: {
                    Label("Find Empty Folders", systemImage: "folder")
                }
                .help("Find the folders that hold nothing")

                Divider()

                Button {
                    model.isHistoryVisible.toggle()
                    if model.isHistoryVisible {
                        Task { await model.reloadHistory() }
                    }
                } label: {
                    Label(
                        model.isHistoryVisible ? "Hide History" : "Show History",
                        systemImage: "clock.arrow.circlepath"
                    )
                }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .help("Tag the picked files, change the order of the groups and open the history")
        }

        ToolbarItem {
            Button {
                model.requestTrashMove()
            } label: {
                Label("Move to Trash", systemImage: "trash")
            }
            // The button is only greyed out when there is nothing to
            // move. A drive that is not allowed is a reason that is
            // said when the button is pressed, and not a button that
            // cannot be pressed: a greyed out button does not show its
            // own tip, and the user is left with a dead button and no
            // word about why.
            .disabled(model.selectedCount == 0 || model.isScanning)
            .help(model.cleanupBlockedReason ?? "Move the selected files to the Trash")
        }

        // The way out of the current scan: the drives and the folders
        // that are picked.
        //
        // The scan is a button of its own, and the other places to scan
        // are in the menu of the actions. The arrow that used to stand
        // next to the scan button was a second thing to look at for the
        // same job, and the bar of the window is better without it.
        ToolbarItem {
            Button {
                Task { await model.startScan() }
            } label: {
                Label(
                    model.isScanning
                        ? "Scanning…"
                        : (model.hasScanned ? "Rescan" : "Scan"),
                    systemImage: model.isScanning ? "stop.circle" : "magnifyingglass"
                )
            }
            .disabled(model.scopeNames.isEmpty || model.isScanning)
            .help(model.isScanning
                ? "The scan is running"
                : "Scan the drives and folders that are picked")
        }
    }

    // MARK: - Sidebar

    /// The binding of the mode picker.
    ///
    /// The picker is bound to the model through a binding of its own,
    /// because the mode is not only changed: the results are read again
    /// when the mode changes.
    private var modeBinding: Binding<ResultsMode> {
        Binding(
            get: { model.resultsMode },
            set: { mode in
                Task { await model.setResultsMode(mode) }
            }
        )
    }

    /// The drives and the folders.
    var sidebar: some View {
        SidebarView()
    }

    /// Adds the folders that were dropped on the window.
    ///
    /// A folder that is dropped on the window is scanned on its own:
    /// the user has shown the app where to look, and a scan of that
    /// place is what they meant.
    private func addDroppedFolders(_ providers: [NSItemProvider]) -> Bool {
        let items = providers

        Task { @MainActor in
            let folders = await DroppedFolders.load(from: items)
            guard !folders.isEmpty else { return }

            await model.scanFolders(folders)
        }

        return true
    }
    // MARK: - Results

    /// The list of duplicate groups.
    var results: some View {
        VStack(spacing: 0) {
            if model.isScanning {
                ScanningView()
            } else if model.resultsMode == .organize {
                OrganizeView()
            } else if model.page.groups.isEmpty {
                EmptyResultsView()
            } else {
                GroupListView()
            }
        }
    }

    // MARK: - Preview

    /// The files of the focused group.
    var preview: some View {
        GroupDetailView()
    }

    // MARK: - Browser

    /// The folder browser, as a panel of the window.
    ///
    /// The panel has its own header, because a panel that is only a
    /// listing cannot be told what folder it is showing.
    private var browserPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Browse Folders")
                    .font(.system(size: Design.sheetTitleSize, weight: .semibold))
                Spacer()

                // The scan is here as well as in the toolbar, because
                // the folder the browser is showing is the folder the
                // user is about to scan.
                //
                // The folder that is picked is the one that is scanned,
                // and not the one that is shown: the user picks the
                // folder and says so.
                Button {
                    Task { await model.scanBrowserFolder() }
                } label: {
                    Label(
                        model.isScanning
                            ? "Scanning…"
                            : (model.hasScanned ? "Rescan" : "Scan"),
                        systemImage: model.isScanning ? "stop.circle" : "magnifyingglass"
                    )
                }
                .disabled(model.browser.path == nil || model.isScanning)
                .help(model.browser.path == nil
                    ? "Choose a folder in the browser first"
                    : (model.browser.selectedFolder == nil
                        ? "Scan the folder that is shown"
                        : "Scan \(model.browser.selectedFolder!.lastPathComponent)"))

                Button {
                    chooseFolderForBrowsing()
                } label: {
                    Label("Open…", systemImage: "folder")
                        .labelStyle(.titleAndIcon)
                }
                .help("Choose a folder to look at")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            FolderBrowserView()
        }
    }

    /// The log of what was done, as a panel of the window.
    private var historyPane: some View {
        HistoryView()
    }

    /// Opens the folder chooser for the browser.
    private func chooseFolderForBrowsing() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Browse"

        if panel.runModal() == .OK, let url = panel.urls.first {
            Task { await model.browser.open(url) }
        }
    }
}

/// The layer that shows over the window when a folder is dragged on it.
struct DropOverlay: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            .background(Color.accentColor.opacity(0.06))
            .padding(10)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// An error that is shown in a sheet.
struct ErrorMessage: Identifiable {
    /// The id of the message.
    var id = UUID()
    /// The text of the message.
    var message: String
}

/// The sheet that asks for the name of a new tag.
///
/// The name is the user's own. The tag is written to the files
/// themselves, so that the same tag shows up in Finder.
struct NewTagSheet: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// The name that is being typed.
    @State private var name = ""

    /// The focus of the text field.
    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text("New Tag")
                .font(.system(size: Design.sheetTitleSize, weight: .semibold))

            TextField("Tag name", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
                .focused($isNameFocused)
                .onSubmit { confirm() }

            Text("The tag is put on the picked files, and it shows up in Finder as well.")
                .font(.system(size: Design.smallSize))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)

            HStack(spacing: 10) {
                Button("Cancel") {
                    model.isNewTagPromptShowing = false
                    model.newTagTargetPaths = []
                }
                .keyboardShortcut(.cancelAction)

                Button("Add Tag") { confirm() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(28)
        .onAppear { isNameFocused = true }
    }

    /// Makes the tag with the name that was typed.
    private func confirm() {
        model.finishNewTag(named: name)
        name = ""
    }
}

/// The sheet that shows an error.
struct ErrorSheet: View {
    /// The message.
    let message: String

    /// Closes the sheet.
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: Design.warningSymbolSize))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)

            // The message can be more than one sentence: the reasons why
            // a file was left alone are said one after another, and each
            // of them stands on its own.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 380, alignment: .leading)

            Button("OK") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(28)
    }

    /// The message, one line at a time.
    private var lines: [String] {
        message
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
