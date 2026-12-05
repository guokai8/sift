import SwiftUI
import AppKit

/// The settings of the app.
///
/// The window is the system's own, and it is opened with the command
/// key and the comma, the way every other Mac app opens its settings.
/// Every control here is bound to a setting that really does something.
struct SettingsView: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            CleanupSettings()
                .tabItem {
                    Label("Cleanup", systemImage: "trash")
                }

            AdvancedSettings()
                .tabItem {
                    Label("Advanced", systemImage: "gearshape.2")
                }

            RulesSettings()
                .tabItem {
                    Label("Rules", systemImage: "list.bullet.rectangle")
                }

            ScheduleSettings()
                .tabItem {
                    Label("Schedule", systemImage: "clock.arrow.circlepath")
                }
        }
        .frame(width: 500, height: 520)
    }
}

/// The general settings: what is scanned, and how the app looks.
struct GeneralSettings: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: appearanceBinding) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.title).tag(appearance)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section {
                Picker("Smallest file reported", selection: minimumSizeBinding) {
                    ForEach(MinimumFileSize.allCases) { size in
                        Text(size.title).tag(size)
                    }
                }

                Toggle("Include hidden files", isOn: hiddenBinding)

                Toggle("Skip files in the cloud", isOn: cloudBinding)
            } header: {
                Text("Scan scope")
            } footer: {
                Text("The files that are too small or hidden are never read at all: the core leaves them out while it walks. A file in the cloud is a placeholder whose data is on a server, and reading it fetches it over the network.")
            }

            Section {
                Picker("Matching", selection: matchModeBinding) {
                    ForEach(MatchMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(model.preferences.matchMode.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Matching")
            } footer: {
                Text("The sampled way finds copies that were renamed after they were copied, and reads only a little of each file. The precise way reads every file whole, and its answer is certain.")
            }

            Section {
                ForEach(FileKind.allCases) { kind in
                    Toggle(kind.title, isOn: kindBinding(kind))
                }
            } header: {
                Text("File kinds")
            } footer: {
                Text("No kind is selected when every box is off, and then every kind of file is scanned.")
            }

            Section {
                Picker("Keep the copy with", selection: keeperRuleBinding) {
                    ForEach(KeeperRule.allCases) { rule in
                        Text(rule.title).tag(rule)
                    }
                }
                Text(model.preferences.keeperRule.explanation)
                    .font(.system(size: Design.smallSize))
                    .foregroundStyle(.secondary)
            } header: {
                Text("Which copy is kept")
            } footer: {
                Text("The rule is a default. A group whose keeper you have chosen by hand keeps that one. The rule is applied when a scan finishes and when it is changed here.")
            }

            Section {
                if model.customTagNames.isEmpty {
                    Text("No tags of your own yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.customTagNames, id: \.self) { name in
                        HStack {
                            TagDot(name: name)
                            Text(name)
                            Spacer()
                            Button {
                                removeTag(name)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Forget this tag")
                            .accessibilityLabel("Forget \(name)")
                        }
                    }
                }
            } header: {
                Text("Your tags")
            } footer: {
                Text("A tag of your own is written to the files, the same way the system's tags are, and it shows up in Finder without a colour of its own. Forgetting a name here does not take the tag off the files.")
            }

            Section {
                Toggle("Show file thumbnails in the inspector", isOn: thumbnailsBinding)
                Toggle("Show the folder browser on launch", isOn: browserBinding)
            } header: {
                Text("Appearance")
            } footer: {
                Text("The thumbnails are made by Quick Look, one file at a time, only when the file is shown. Turning them off makes the inspector quicker on large groups.")
            }

            Section {
                LabeledContent("Core version", value: model.coreVersion)
            }
        }
        .formStyle(.grouped)
    }

    /// The appearance, bound to the preferences.
    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { model.preferences.appearance },
            set: { model.preferences.appearance = $0 }
        )
    }

    /// The smallest reported file, bound to the preferences.
    private var minimumSizeBinding: Binding<MinimumFileSize> {
        Binding(
            get: { MinimumFileSize(rawValue: model.preferences.minimumFileSize) ?? .any },
            set: { model.preferences.minimumFileSize = $0.rawValue }
        )
    }

    /// The hidden files, bound to the preferences.
    private var hiddenBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.includeHiddenFiles },
            set: { model.preferences.includeHiddenFiles = $0 }
        )
    }

    /// The way the files are matched, bound to the preferences.
    private var matchModeBinding: Binding<MatchMode> {
        Binding(
            get: { model.preferences.matchMode },
            set: { model.preferences.matchMode = $0 }
        )
    }

    /// The files in the cloud, bound to the preferences.
    private var cloudBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.skipsCloudFiles },
            set: { model.preferences.skipsCloudFiles = $0 }
        )
    }

    /// One kind of file, bound to the preferences.
    ///
    /// The kinds are kept as their names, and the names are turned into
    /// the extensions the core knows when the scan starts.
    private func kindBinding(_ kind: FileKind) -> Binding<Bool> {
        Binding(
            get: { model.preferences.fileKinds.contains(kind.rawValue) },
            set: { isOn in
                var kinds = model.preferences.fileKinds
                if isOn {
                    if !kinds.contains(kind.rawValue) {
                        kinds.append(kind.rawValue)
                    }
                } else {
                    kinds.removeAll { $0 == kind.rawValue }
                }
                model.preferences.fileKinds = kinds
            }
        )
    }

    /// The rule that chooses the keeper, bound to the preferences.
    private var keeperRuleBinding: Binding<KeeperRule> {
        Binding(
            get: { model.preferences.keeperRule },
            set: { model.preferences.keeperRule = $0 }
        )
    }

    /// Forgets a tag the user has made.
    ///
    /// The tag stays on the files it was put on. Only the name is
    /// forgotten, so that the menu does not offer it any more.
    private func removeTag(_ name: String) {
        model.preferences.customTagNames.removeAll { $0 == name }
        model.refreshKnownTagNames()
    }

    /// The thumbnails, bound to the preferences.
    private var thumbnailsBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.showsThumbnails },
            set: { model.preferences.showsThumbnails = $0 }
        )
    }

    /// The folder browser, bound to the preferences.
    private var browserBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.showsBrowserPanel },
            set: { model.preferences.showsBrowserPanel = $0 }
        )
    }
}

/// The cleanup settings: where files may be moved, and how.
struct CleanupSettings: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Ask before moving files to the Trash", isOn: confirmationBinding)
            } footer: {
                Text("The keeper of every group is never moved, whatever this is set to.")
            }

            Section {
                Toggle("Remember the permission across launches", isOn: rememberBinding)
            } header: {
                Text("Safety")
            } footer: {
                Text("The permission is kept for the identity of the disk, not for its name. A disk that is unmounted and replaced does not inherit it. Turning this off takes the remembered permissions away.")
            }

            Section {
                if model.volumes.isEmpty {
                    Text("No drives are mounted.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.volumes) { volume in
                        Toggle(isOn: Binding(
                            get: { model.isCleanupAllowed(volume) },
                            set: { allowed in
                                Task { await model.setCleanupAllowed(allowed, for: volume) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(volume.name)
                                Text(volume.mount)
                                    .font(.system(size: Design.smallSize))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(volume.isReadOnly)
                        .help(model.cleanupBlockedReason(volume) ?? "Allow cleanup on this drive")
                    }
                }
            } header: {
                Text("Drives cleanup is allowed on")
            } footer: {
                Text("A drive that is unmounted and replaced does not inherit the permission, because the permission is for the drive's own identity and not for its name.")
            }
        }
        .formStyle(.grouped)
    }

    /// The confirmation, bound to the preferences.
    private var confirmationBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.confirmsBeforeTrash },
            set: { model.preferences.confirmsBeforeTrash = $0 }
        )
    }

    /// The remembering of the permission, bound to the preferences.
    private var rememberBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.remembersCleanupPermission },
            set: { model.preferences.remembersCleanupPermission = $0 }
        )
    }
}

/// The advanced settings: the folders no scan ever enters.
struct AdvancedSettings: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    /// Whether the technical details of a file are open.
    ///
    /// The same setting opens the disclosure in the inspector, so that
    /// the details are open in one place or in the other and not in both.
    @AppStorage(PreferenceKey.advancedDetails) private var showsAdvancedDetails = false

    var body: some View {
        Form {
            Section {
                Toggle("Show the advanced details in the inspector", isOn: $showsAdvancedDetails)
            } header: {
                Text("Advanced details")
            } footer: {
                Text("The details are the full hash, the inode and the device of a file. They are for a person who is looking for them, and they are closed by default.")
            }

            Section {
                Picker("Pictures that look the same may differ by", selection: $model.preferences.similarPictureDistance) {
                    Text("0 bits — only the same picture").tag(0)
                    Text("4 bits — nearly the same").tag(4)
                    Text("6 bits — the default").tag(6)
                    Text("10 bits — loosely alike").tag(10)
                    Text("14 bits — very loosely alike").tag(14)
                }            } header: {
                Text("Similar pictures")
            } footer: {
                Text("Two pictures are the same picture in another format when their hashes differ in few bits. A bigger number finds more pictures, and finds pictures that do not really look the same. The default is six bits out of sixty-four.")
            }

            Section {
                Picker("Groups are shown in the order", selection: sortBinding) {
                    ForEach(GroupSort.allCases) { sort in
                        Text(sort.title).tag(sort)
                    }
                }

                Picker("Buckets are shown in the order", selection: bucketSortBinding) {
                    ForEach(BucketSort.allCases) { sort in
                        Text(sort.title).tag(sort)
                    }
                }

                Toggle("Smallest first", isOn: groupSortDescendingBinding)
                    .disabled(!model.preferences.groupSort.canReverse)

                Toggle("Least first", isOn: bucketSortDescendingBinding)

                Picker("Show groups with at least", selection: minimumCopiesBinding) {
                    Text("2 copies").tag(2)
                    Text("3 copies").tag(3)
                    Text("4 copies").tag(4)
                    Text("5 copies").tag(5)
                }
            } header: {
                Text("Results")
            } footer: {
                Text("The biggest duplicates come first by default. The order can be turned over, and the buckets can be ordered by the space that can be freed, by the number of files or by the number of groups. The groups are ordered and counted by the core, so that the window holds one page and not the whole result set.")
            }

            Section {
                if model.preferences.excludedFolders.isEmpty {
                    Text("No folders are excluded.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.preferences.excludedFolders, id: \.self) { folder in
                        HStack {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(folder.path)
                                .lineLimit(1)
                                .truncationMode(.head)
                            Spacer()
                            Button {
                                remove(folder)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Do not exclude this folder")
                            .accessibilityLabel("Stop excluding \(folder.lastPathComponent)")
                        }
                    }
                }

                Button {
                    chooseFolders()
                } label: {
                    Label("Add Folder…", systemImage: "plus")
                }
            } header: {
                Text("Excluded folders")
            } footer: {
                Text("A scan never enters these folders, so nothing in them is read at all. The system folders and the applications are always left alone.")
            }
        }
        .formStyle(.grouped)
    }

    /// Removes a folder from the excluded ones.
    private func remove(_ folder: URL) {
        model.preferences.excludedFolders.removeAll { $0 == folder }
    }

    /// The order the groups are shown in, bound to the preferences.
    private var sortBinding: Binding<GroupSort> {
        Binding(
            get: { model.preferences.groupSort },
            set: { model.preferences.groupSort = $0 }
        )
    }

    /// The order the buckets are shown in, bound to the preferences.
    private var bucketSortBinding: Binding<BucketSort> {
        Binding(
            get: { model.preferences.bucketSort },
            set: { sort in Task { await model.setBucketSort(sort) } }
        )
    }

    /// Whether the order of the groups is the other way round, bound to
    /// the preferences.
    private var groupSortDescendingBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.groupSortDescending },
            set: { value in Task { await model.setGroupSortDescending(value) } }
        )
    }

    /// Whether the order of the buckets is the other way round, bound to
    /// the preferences.
    private var bucketSortDescendingBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.bucketSortDescending },
            set: { value in Task { await model.setBucketSortDescending(value) } }
        )
    }

    /// The smallest number of copies a group must have, bound to the
    /// preferences.
    private var minimumCopiesBinding: Binding<Int> {
        Binding(
            get: { model.preferences.minimumCopies },
            set: { model.preferences.minimumCopies = $0 }
        )
    }

    /// Opens the folder chooser.
    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"

        if panel.runModal() == .OK {
            let existing = Set(model.preferences.excludedFolders)
            for url in panel.urls where !existing.contains(url) {
                model.preferences.excludedFolders.append(url)
            }
        }
    }
}

/// The rules of the app: what a cleanup should do, and what it should
/// never touch.
///
/// The rules live in a file of their own, so that they can be written
/// down once and used again. This page shows the file, and it can be
/// opened and written by hand.
struct RulesSettings: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                if let rules = model.rules {
                    if let recipe = rules.recipe {
                        LabeledContent("Cleanup", value: "\(recipe.paths.count) folder(s)")
                        LabeledContent("Keeps", value: (rules.recipeKeeperRule ?? model.preferences.keeperRule).title)
                        LabeledContent("Moves the files", value: recipe.movesFiles == true ? "Yes" : "No")
                    } else {
                        Text("The file has no cleanup in it.")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("There are no rules yet.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("The rules file")
            } footer: {
                Text("The rules are in a JSON file, so that they can be written by hand and read by anything else. A cleanup that moves the files on its own has to be asked for in the file.")
            }

            if let problem = model.rulesProblem {
                Section {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    openTheRulesFile()
                } label: {
                    Label("Open the Rules File", systemImage: "doc.text")
                }

                Button {
                    revealTheRulesFile()
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .disabled(model.rules == nil)

                Button {
                    model.loadRules()
                } label: {
                    Label("Read the File Again", systemImage: "arrow.clockwise")
                }
            } header: {
                Text("The file")
            } footer: {
                Text("The file is at \(CleanupRules.fileURL.path).")
            }
        }
        .formStyle(.grouped)
    }

    /// Opens the rules file in the editor of the system.
    private func openTheRulesFile() {
        let url = CleanupRules.fileURL

        if !FileManager.default.fileExists(atPath: url.path) {
            // The file is made when it is opened, so that the person
            // has something to write in.
            let empty = CleanupRules()
            try? empty.save()
        }

        NSWorkspace.shared.open(url)
    }

    /// Shows the rules file in the Finder.
    private func revealTheRulesFile() {
        NSWorkspace.shared.activateFileViewerSelecting([CleanupRules.fileURL])
    }
}

/// The scheduled scan: the background agent that runs a scan on a
/// timer.
///
/// The agent belongs to the system's own background items, and the
/// user can turn it off there as well. The scan never removes anything
/// on its own: it finds the duplicates and writes down where they are.
struct ScheduleSettings: View {
    /// The state of the app.
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Run a scan on a schedule", isOn: scheduledBinding)

                Picker("Run", selection: $model.scheduleInterval) {
                    ForEach(ScheduleInterval.allCases) { interval in
                        Text(interval.title).tag(interval)
                    }
                }
                .disabled(!model.isScheduledScanOn)

                Picker("At", selection: $model.scheduleHour) {
                    ForEach(0..<24, id: \.self) { hour in
                        Text(String(format: "%02d:00", hour)).tag(hour)
                    }
                }
                .disabled(!model.isScheduledScanOn || model.scheduleInterval == .hourly)

                Picker("On", selection: $model.scheduleWeekday) {
                    ForEach(0..<7, id: \.self) { day in
                        Text(ScheduleInterval.weekdayNames[day]).tag(day)
                    }
                }
                .disabled(!model.isScheduledScanOn || model.scheduleInterval != .weekly)
            } header: {
                Text("Scheduled scan")
            } footer: {
                Text("The scan runs in the background, whether the app is open or not. It finds the duplicates and writes them down; it never moves anything to the Trash on its own.")
            }

            if let message = model.scheduleMessage {
                Section {
                    Text(message)
                        .font(.system(size: Design.bodySize))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            Task { await model.reloadScheduleStatus() }
        }
    }

    /// Whether the agent is on, bound to the model.
    ///
    /// The binding is not the preference but the model, because turning
    /// the agent on writes a file into the user's own folders and asks
    /// the system's background items to load it.
    private var scheduledBinding: Binding<Bool> {
        Binding(
            get: { model.isScheduledScanOn },
            set: { on in
                Task { await model.setScheduledScan(on) }
            }
        )
    }
}
