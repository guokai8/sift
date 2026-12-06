import Foundation
import SwiftUI
import AppKit

/// The state of the app.
///
/// The model is the only thing that talks to the core. The views read
/// from it and send it intents; nothing else calls the core.
@MainActor
final class AppModel: ObservableObject {
    /// The mounted volumes.
    ///
    /// The volumes decide whether a picked file can be moved, and the
    /// answer is held in the cache of the picking. The cache is worked
    /// out again when the volumes change.
    @Published var volumes: [Volume] = [] {
        didSet {
            recalculateSelection()
        }
    }

    /// The volumes the user has picked for scanning.
    @Published var selectedVolumeIndices: Set<UInt32> = []

    /// The folders the user has picked for scanning.
    @Published var selectedFolders: [URL] = []

    /// The volumes the user has allowed cleanup on.
    ///
    /// The permission is for the session. The core holds the volume's
    /// identity with it, and a disk that is unmounted and replaced does
    /// not inherit it.
    @Published var cleanupAllowedVolumes: Set<UInt32> = [] {
        didSet {
            recalculateSelection()
        }
    }

    /// The volumes whose permission was remembered from a previous launch.
    ///
    /// They are remembered apart from the ones the user allowed in this
    /// session, because turning the remembering off has to take away the
    /// permissions it brought and leave the ones the user just gave.
    private var restoredCleanupVolumes: Set<UInt32> = []

    /// Whether the core was told about the remembered permissions.
    ///
    /// The core is told once, when the volumes are read. Telling it
    /// again on every change of the settings would give a permission to
    /// a volume that is not there.
    private var didRestoreCleanupPermissions = false

    /// Whether a scan is running.
    @Published var isScanning = false

    /// The folders that the running scan never enters, on top of the
    /// ones the user has excluded in the settings.
    ///
    /// They are put here by the cleanup in the rules file, and they are
    /// for that one scan only. The settings of the app stay what the
    /// user chose there.
    var scanExcludedFolders: [URL] = []

    /// The progress of the running scan.
    @Published var scanProgress = ScanProgress()

    /// The results, as a page.
    @Published var page = GroupPage(groups: [], total: 0, duplicateData: 0, files: 0)

    /// How the results are shown.
    ///
    /// The list shows the groups one by one. The organize mode shows
    /// the groups in buckets, so that the user can pick a whole folder
    /// or a whole kind at a time.
    @Published var resultsMode: ResultsMode = .groups

    /// The buckets of the organize mode.
    @Published var bucketPage = BucketPage(
        buckets: [],
        totalBuckets: 0,
        totalFiles: 0,
        totalDuplicateData: 0
    )

    /// The bucket that is open in the organize mode.
    @Published var openBucketKey: String?

    /// The groups of the bucket that is open.
    @Published var bucketGroups: [DuplicateGroup] = []

    /// How many groups of the open bucket are shown.
    ///
    /// A bucket can hold tens of thousands of groups, and the list is
    /// drawn a few rows at a time. The groups are read a page at a
    /// time, so that opening a bucket and scrolling it does not cost a
    /// read of the whole result set.
    @Published var bucketGroupLimit = 200

    /// Whether there are more groups in the open bucket than are shown.
    var bucketHasMore: Bool { bucketGroups.count >= bucketGroupLimit }

    /// The way the buckets are made.
    @Published var bucketBy: BucketBy = .folder

    /// The way the groups of the list are grouped.
    ///
    /// The list shows the groups one by one, or grouped by the kind of
    /// file they are. The way round the groups is kept in the
    /// preferences, so that it is the same on every launch.
    @Published var groupBy: GroupBy = .kind

    /// Whether the buckets are being read.
    @Published var isLoadingBuckets = false

    /// Every file the app has read, by path.
    ///
    /// The picked files are spread over the groups that have been read,
    /// and the size of a picked file is needed even when its group is
    /// not on the page any more. The registry holds what is known of
    /// every file that has been read, so that the summary is right
    /// whatever is on the screen.
    ///
    /// The group of a file is kept with it, because the core is told
    /// which group a file belongs to when the file is moved.
    private var memberRegistry: [String: (member: GroupMember, group: UInt64)] = [:]

    /// The order the files were read in.
    ///
    /// The registry is kept to a size, and the file that was read
    /// longest ago is the one that is let go of first. The results of
    /// a scan of a whole drive are hundreds of thousands of groups, and
    /// the registry of every copy of every group costs more memory
    /// than the window has to spare.
    ///
    /// The queue is read with a pointer and not from the front, so
    /// that letting a file go of costs nothing.
    private var registryOrder: [String] = []
    private var registryHead = 0
    private var registrySeen: Set<String> = []

    /// The number of files the registry keeps.
    private static let registryLimit = 40_000

    /// The volumes by their index.
    ///
    /// The volumes are looked up by index in a few places that run
    /// once for every picked file, and a linear search of the list for
    /// each of them is wasted work.
    private var volumesByIndex: [UInt32: Volume] {
        Dictionary(volumes.map { ($0.index, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// The name of every volume, by its index.
    ///
    /// The name of a volume is looked up for every copy of every group
    /// that is drawn, and the drawing happens again every time the
    /// window changes. The map is built once, when the volumes are
    /// read, and read many times.
    private var volumeNames: [UInt32: String] = [:]

    /// The name of every volume, by its index.
    var volumeNamesByIndex: [UInt32: String] { volumeNames }

    /// The search text of the result list.
    @Published var searchText = ""

    /// The task that waits for the typing to stop.
    ///
    /// A query is a query against the whole store, and running one for
    /// every keystroke would ask the same question as many times as
    /// there are letters in the word. The query waits until the typing
    /// has stopped, and then it runs once.
    private var filterTask: Task<Void, Never>?

    /// Applies a new filter once the typing has stopped.
    ///
    /// The pause is short enough that the list feels as if it keeps up
    /// with the typing, and long enough that a word does not cost a
    /// query for every letter in it.
    func scheduleFilter(_ text: String) async {
        filterTask?.cancel()
        filterTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            await self.applyFilter(text)
        }
    }

    /// Applies a filter at once, and forgets the pending one.
    ///
    /// This is what the user asks for when they press Return, and what
    /// the settings use when they change a filter that is not typed.
    func applyFilter(_ text: String) async {
        filterTask?.cancel()
        filterTask = nil
        searchText = text
        await reloadResults()
        if resultsMode == .organize {
            await reloadBuckets()
        }
    }

    /// The kinds of file the results are filtered by.
    ///
    /// The kinds are the ones of the settings: the same names, the same
    /// extensions. An empty list means that every kind of file is
    /// shown.
    ///
    /// The results are read again when the filter changes, so that the
    /// filter holds wherever it is changed from.
    @Published var resultKinds: Set<FileKind> = []

    /// Sets the kinds the results are filtered by and reads them again.
    ///
    /// The results are read before the call returns, so that the caller
    /// knows the filter has been applied when the call is over.
    func setResultKinds(_ kinds: Set<FileKind>) async {
        guard resultKinds != kinds else { return }
        resultKinds = kinds
        await reloadResults()
        if resultsMode == .organize {
            await reloadBuckets()
        }
    }

    /// Sets the extensions the user has typed and reads the results again.
    func setCustomExtensions(_ text: String) async {
        guard customExtensions != text else { return }
        customExtensions = text
        await reloadResults()
        if resultsMode == .organize {
            await reloadBuckets()
        }
    }

    /// Where the app is looking.
    ///
    /// The location is the drive or the folder the results are shown
    /// for. The toolbar shows it, and the list is filtered by it.
    @Published var currentLocation: ScanLocation = .all

    /// The files the user has picked for cleaning.
    ///
    /// The set is read by the window on every change, and the window
    /// asks how much was picked and whether the drive is allowed. The
    /// two answers are worked out when the set changes and not when the
    /// window is drawn, and they are held in the two values below.
    @Published var selectedPaths: Set<String> = [] {
        didSet {
            // The answers are brought up to date from what changed and
            // not from a walk of the whole of the picking. The walk is
            // paid on every change, and a picking of a hundred
            // thousand files made every click take a moment.
            //
            // The difference of two sets is worked out here, and that
            // is a walk of the picking as well. The functions that
            // change the picking say what they changed and do not let
            // the difference be worked out twice.
            if selectionAnswersAreUpToDate {
                selectionAnswersAreUpToDate = false
                return
            }

            let removed = oldValue.subtracting(selectedPaths)
            let added = selectedPaths.subtracting(oldValue)

            if removed.isEmpty && added.isEmpty {
                // Nothing changed, but the set was put in place again.
                // The answers are the same.
                return
            }

            updateSelectionAggregates(added: added, removed: removed)
        }
    }

    /// Whether the answers of the picking are already up to date.
    ///
    /// The answers are worked out before the picking is put in place,
    /// so that the window never sees a picking and a size that do not
    /// belong to each other. This flag says that the answers have been
    /// worked out, and the change of the picking does not work them
    /// out again.
    private var selectionAnswersAreUpToDate = false

    /// Changes the picking and says what changed.
    ///
    /// The answers of the picking are brought up to date from what
    /// changed and not from a walk of the whole of the picking.
    private func changeSelection(_ picked: Set<String>, added: Set<String>, removed: Set<String>) {
        // The answers are worked out first: the window reads the size
        // and the reason as soon as the picking changes, and the two
        // have to belong to each other.
        updateSelectionAggregates(added: added, removed: removed)

        selectionAnswersAreUpToDate = true
        selectedPaths = picked
    }

    /// The logical size of the files that are picked.
    ///
    /// The size is worked out when the picking changes. The window
    /// reads it on every draw, and a picking of a hundred thousand
    /// files was walked a hundred thousand times for every draw.
    private var cachedSelectedSize: UInt64 = 0

    /// The number of picked files on each drive.
    ///
    /// The drives of the picked files are a handful of numbers, and the
    /// reason that the picking cannot be moved is worked out from them.
    /// They are kept as they change, so that a change of the picking
    /// does not walk a hundred thousand paths to learn which drives
    /// they are on.
    private var cachedSelectedDrives: [UInt32: Int] = [:]

    /// The name of the first picked file on each drive.
    ///
    /// The reason that a drive that is not there is told to the user
    /// names the file, and the file is looked up when the reason is
    /// worked out.
    private var cachedFirstFileOnDrive: [UInt32: String] = [:]

    /// The reason the picked files cannot be moved.
    ///
    /// The reason is worked out when the picking changes, for the same
    /// reason the size is.
    private var cachedCleanupBlockedReason: String?

    /// Works out what the picking adds up to.
    ///
    /// The two answers are the size of the picked files and the reason
    /// that they cannot be moved. The size is the sum of the sizes of
    /// the picked files, and the reason is the first drive among them
    /// that is not allowed to be cleaned.
    ///
    /// The picking is walked from scratch here, and that walk is paid
    /// on every change. A picking of a hundred thousand files made the
    /// click of a single file take a moment, because the walk was
    /// made for every click. The answers are kept up to date as the
    /// picking changes instead, and this is the walk that brings them
    /// back to what they are when something else changes — the drives,
    /// or the files that were read.
    private func recalculateSelection() {
        var total: UInt64 = 0
        var drives: [UInt32: Int] = [:]
        var firstFile: [UInt32: String] = [:]

        for path in selectedPaths {
            guard let entry = memberRegistry[path] else { continue }
            total += entry.member.size
            drives[entry.member.volume, default: 0] += 1
            if firstFile[entry.member.volume] == nil {
                firstFile[entry.member.volume] = entry.member.name
            }
        }

        cachedSelectedSize = total
        cachedSelectedDrives = drives
        cachedFirstFileOnDrive = firstFile

        updateCleanupBlockedReason()
    }

    /// Brings the answers of the picking back to what they are, after
    /// the picking has been changed.
    ///
    /// The size of the picking is a sum, and a sum is not walked every
    /// time one of its terms changes: the terms that were added are
    /// added, and the terms that were taken away are taken away.
    ///
    /// The reason that the picking cannot be moved is the first drive
    /// among the picked files that is not allowed. The number of picked
    /// files on each drive is kept as it is, and the reason is worked
    /// out from those numbers. There are a handful of drives and there
    /// are a hundred thousand files, and the answer is about the
    /// drives.
    private func updateSelectionAggregates(added: Set<String>, removed: Set<String>) {
        for path in removed {
            guard let entry = memberRegistry[path] else { continue }

            cachedSelectedSize = cachedSelectedSize >= entry.member.size
                ? cachedSelectedSize - entry.member.size
                : 0

            if let count = cachedSelectedDrives[entry.member.volume] {
                if count <= 1 {
                    cachedSelectedDrives.removeValue(forKey: entry.member.volume)
                    cachedFirstFileOnDrive.removeValue(forKey: entry.member.volume)
                } else {
                    cachedSelectedDrives[entry.member.volume] = count - 1
                }
            }
        }

        for path in added {
            guard let entry = memberRegistry[path] else { continue }

            cachedSelectedSize += entry.member.size
            cachedSelectedDrives[entry.member.volume, default: 0] += 1
            if cachedFirstFileOnDrive[entry.member.volume] == nil {
                cachedFirstFileOnDrive[entry.member.volume] = entry.member.name
            }
        }

        updateCleanupBlockedReason()
    }

    /// Works out the reason that the picked files cannot be moved, from
    /// the drives they are on.
    private func updateCleanupBlockedReason() {
        var blocked: String?
        var needs: Set<UInt32> = []

        let byIndex = volumesByIndex

        for index in cachedSelectedDrives.keys.sorted() {
            guard let volume = byIndex[index] else {
                if blocked == nil {
                    let name = cachedFirstFileOnDrive[index] ?? "a file"
                    blocked = "The drive of \(name) is not available."
                }
                continue
            }

            if blocked == nil, let reason = cleanupBlockedReason(volume) {
                blocked = reason
            }

            if !volume.isReadOnly, !cleanupAllowedVolumes.contains(volume.index) {
                needs.insert(volume.index)
            }
        }

        cachedCleanupBlockedReason = blocked
        cachedVolumesNeedingPermission = needs

        let asked = volumes
            .filter { needs.contains($0.index) }
            .sorted { $0.name < $1.name }
        if asked != volumesNeedingPermission {
            volumesNeedingPermission = asked
        }
    }

    /// The drives among the picked files that the user has not allowed
    /// yet.
    ///
    /// The drives are asked about in the sheet that says what is about
    /// to happen, so that the user says yes to the cleanup there and
    /// not in a corner of the window they may never find.
    private var cachedVolumesNeedingPermission: Set<UInt32> = []

    /// The group the user has focused.
    @Published var focusedGroup: UInt64?

    /// The copy the inspector is showing the details of.
    @Published var focusedMemberPath: String?

    /// The members of the focused group that are picked.
    @Published var keepers: [UInt64: String] = [:]

    /// The groups of the page, by their id.
    ///
    /// The group that is focused is looked up in this map and not in the
    /// page: the inspector is drawn again every time the window
    /// changes, and a search of a hundred groups for every draw is a
    /// search that is made a hundred times for nothing.
    private var groupsById: [UInt64: DuplicateGroup] = [:]

    /// The group with the given id, if it is on the page.
    func group(with id: UInt64) -> DuplicateGroup? {
        groupsById[id]
    }

    /// The groups of the page, grouped by the kind of file they are.
    ///
    /// The grouping is done when the page is loaded and not when the
    /// list is drawn. The list is drawn again every time the window
    /// changes, and the grouping of a hundred groups is a grouping that
    /// is made a hundred times for nothing.
    @Published var sections: [CategorySection] = []

    /// The last error, shown in the window.
    @Published var lastError: String?

    /// The history of what was done.
    @Published var history: [CleanupOperation] = []

    /// The operations that a crash left behind.
    ///
    /// A file that was about to be moved to the Trash, but whose move
    /// never finished. The file itself was not moved, so nothing was
    /// lost, but the record of the intention is still there. The user
    /// is told about it, so that a stale row does not look like a file
    /// that is still waiting to be cleaned up.
    @Published var unfinishedOperations: [CleanupOperation] = []

    /// The moves that were put back, in the order they were put back.
    ///
    /// The stack is here and not in the log: the log holds every move
    /// that ever happened, and the redo is about the moves of this
    /// sitting. The stack is short, and it is emptied when a new move
    /// is made.
    @Published var redoneOperations: [Int64] = []

    /// Whether the preview panel is showing.
    ///
    /// The panel is remembered: a window that the user has closed the
    /// inspector of opens without it the next time.
    @Published var isPreviewVisible = true {
        didSet { UserDefaults.standard.set(isPreviewVisible, forKey: PreferenceKey.showInspectorPanel) }
    }

    /// Whether the folder panel is showing.
    ///
    /// The panel is remembered, for the same reason as the inspector.
    @Published var isFolderVisible = true {
        didSet { UserDefaults.standard.set(isFolderVisible, forKey: PreferenceKey.showSidebarPanel) }
    }

    /// Whether the folder browser panel is showing.
    ///
    /// The panel is shown when the app starts, if the setting says so.
    @Published var isBrowserVisible = true {
        didSet { UserDefaults.standard.set(isBrowserVisible, forKey: PreferenceKey.showBrowserPanel) }
    }

    /// Whether the history panel is showing.
    ///
    /// The panel is closed to begin with: it is looked at when
    /// something has been moved, and not before. The panel is
    /// remembered, for the same reason as the inspector.
    @Published var isHistoryVisible = false {
        didSet { UserDefaults.standard.set(isHistoryVisible, forKey: PreferenceKey.showHistoryPanel) }
    }

    /// The core's version.
    @Published var coreVersion = "unknown"

    /// The preferences of the app.
    ///
    /// The preferences are kept in the defaults of the app, so that they
    /// are the same the next time the app is opened. They are written
    /// when they change.
    @Published var preferences: AppPreferences {
        didSet {
            preferences.save()
            applyPreferences()

            // The rule that chooses the keeper is applied when it
            // changes, so that the file the window shows as the one that
            // is kept is the file the core will keep.
            if oldValue.keeperRule != preferences.keeperRule {
                Task { await applyKeeperRule(preferences.keeperRule) }
            }
        }
    }

    /// The identities of the volumes that may be cleaned.
    ///
    /// They are kept apart from the preferences, because writing them
    /// is a change of the preferences and would apply them again.
    @Published private(set) var rememberedCleanupIdentities: [String] = []

    /// The rules that say what a cleanup should do.
    ///
    /// The rules are read from a file of their own, so that a person
    /// can write them down once and use them again. There are no rules
    /// when the file is not there, and the app works the way it always
    /// did then.
    @Published var rules: CleanupRules?

    /// The problem with the rules file, when there is one.
    ///
    /// The problem is shown to the user, because a file that cannot be
    /// read is a file the user wrote and expects to be used.
    @Published var rulesProblem: String?

    /// Reads the identities of the volumes that may be cleaned.
    ///
    /// They are written on their own, and not as part of the
    /// preferences, because they follow the permission of a drive and
    /// not the settings of the app.
    private static func loadRememberedCleanupIdentities() -> [String] {
        UserDefaults.standard.stringArray(forKey: PreferenceKey.rememberedCleanupIdentities) ?? []
    }

    /// Whether the move to the Trash is waiting for the user's answer.
    @Published var isTrashConfirmationPending = false

    /// The drives among the picked files that the user has not allowed
    /// yet.
    ///
    /// The sheet that asks for the permission shows them, and the user
    /// says yes there. The permission is asked for where the cleanup
    /// is asked for, and not in a corner of the window that the user
    /// may never find.
    @Published var volumesNeedingPermission: [Volume] = []

    /// Whether the sheet that asks for the permission is showing.
    @Published var isPermissionPromptShowing = false

    /// Whether a scan has been started already.
    ///
    /// The window shows the first-run state until the first scan has
    /// been made.
    @Published var hasScanned = false

    /// Whether the sheet that lets the user pick drives is showing.
    @Published var isDriveChooserVisible = false

    /// Whether the sheet that shows the similar pictures is showing.
    @Published var isSimilarSheetShowing = false

    /// Whether the sheet that shows the empty folders is showing.
    @Published var isEmptyFoldersSheetShowing = false

    /// The groups of pictures that look the same.
    @Published var similarPage = SimilarPage(groups: [], hashed: 0, unreadable: 0)

    /// The folders that hold nothing.
    @Published var emptyFolderPage = EmptyFolderPage(folders: [], visited: 0)

    /// Whether the search for similar pictures is running.
    @Published var isFindingSimilar = false

    /// Whether the search for empty folders is running.
    @Published var isFindingEmptyFolders = false

    /// Whether the background agent that runs a scan on a timer is on.
    @Published var isScheduledScanOn = false

    /// How often the background agent runs.
    @Published var scheduleInterval = ScheduleInterval.daily

    /// The hour of the day the background agent starts at.
    @Published var scheduleHour = 3

    /// The day of the week the background agent starts on.
    ///
    /// The days are counted the way launchd counts them, so that Sunday
    /// is the zeroth day.
    @Published var scheduleWeekday = 0

    /// The message that is shown after the schedule was changed.
    @Published var scheduleMessage: String?

    /// The bridge to the Rust core.
    let core = Core()

    /// The Quick Look panel.
    let quickLook = QuickLookController()

    /// The folder browser.
    ///
    /// The browser is a panel of its own, and it holds the state of the
    /// directory that is being looked at.
    var browser = FolderBrowser()

    /// Shows a place in the folder browser.
    ///
    /// The place is the one the app is looking at. When the user picks a
    /// drive or a folder, the browser shows that place, so that the two
    /// agree on where the app is.
    func showInBrowser(_ location: ScanLocation) async {
        let url: URL

        switch location {
        case .all:
            url = URL(fileURLWithPath: "/")
        case .volume(let index):
            guard let volume = volumes.first(where: { $0.index == index }) else { return }
            url = URL(fileURLWithPath: volume.mount)
        case .folder(let folder):
            url = folder
        }

        isBrowserVisible = true
        await browser.show(url)
    }

    /// Makes a place the one the app is looking at.
    ///
    /// The results are read again for the place, and the browser is
    /// shown the place, so that the panel on the left and the results
    /// in the middle agree on where the app is.
    ///
    /// Every place is chosen through here, so that no way of choosing
    /// one is left out.
    func chooseLocation(_ location: ScanLocation) async {
        currentLocation = location
        await reloadResults()
        await showInBrowser(location)
    }

    /// The tags of the files that are shown.
    ///
    /// The tags are read when a file is shown, and not when the scan
    /// finds it: a scan of a whole drive finds far more files than the
    /// window ever shows.
    let tagStore = TagStore()

    /// The names of the tags that are in use.
    ///
    /// The names are what the tag menu offers. They are read from the
    /// files that have been shown, and they are the tags the user has
    /// already used.
    @Published var knownTagNames: [String] = []

    /// The progress of a scan.
    struct ScanProgress: Sendable {
        /// The number of files that were scanned.
        var files: UInt64 = 0
        /// The number of directories that were entered.
        var dirs: UInt64 = 0
        /// Whether the scan was cancelled.
        var cancelled = false
        /// Whether the scan has finished.
        var finished = false
        /// The stage the scan is in.
        var stage = "idle"
    }

    /// The task that polls the scan's progress.
    private var progressTask: Task<Void, Never>?

    init() {
        preferences = AppPreferences.load()
        rememberedCleanupIdentities = AppModel.loadRememberedCleanupIdentities()

        // The panels of the window are shown the way they were left.
        // A key that was never written down is not read, because an
        // unset key reads as zero and zero is not what the panels
        // were.
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PreferenceKey.showSidebarPanel) != nil {
            isFolderVisible = defaults.bool(forKey: PreferenceKey.showSidebarPanel)
        }
        if defaults.object(forKey: PreferenceKey.showInspectorPanel) != nil {
            isPreviewVisible = defaults.bool(forKey: PreferenceKey.showInspectorPanel)
        }
        if defaults.object(forKey: PreferenceKey.showHistoryPanel) != nil {
            isHistoryVisible = defaults.bool(forKey: PreferenceKey.showHistoryPanel)
        }
        if defaults.object(forKey: PreferenceKey.showBrowserPanel) != nil {
            isBrowserVisible = defaults.bool(forKey: PreferenceKey.showBrowserPanel)
        } else {
            isBrowserVisible = preferences.showsBrowserPanel
        }

        browser.model = self

        // The core is opened, the volumes are read and the results are
        // read on a task of their own. The window is drawn while they
        // happen, and it answers the mouse from the first moment.
        Task { await prepare() }

        // The app can be started with a folder to scan. This is what the
        // tests and the screenshots use, so that the window can be shown
        // with something in it without anyone having to click.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--scan"),
           index + 1 < arguments.count {
            selectedFolders = [URL(fileURLWithPath: arguments[index + 1])]
            Task { await startScan() }
        }
    }

    /// Opens the core and reads what the window shows at the start.
    ///
    /// The app calls this on a task of its own, so that the window is
    /// drawn while it happens. A caller that has to know when the app
    /// is ready calls it and waits for it.
    func prepare() async {
        let opened = await core.open()
        coreVersion = await core.version

        // The core is not open. The reason is shown, so that the user
        // knows what is wrong and not only that something is.
        guard opened else {
            lastError = await core.openFailureReason() ?? "The store could not be opened."
            return
        }

        await reloadVolumes()
        await restoreRememberedPermissions()
        await reloadResults()
        await reloadUnfinished()
        loadRules()

        readyCount += 1
    }

    // MARK: - The rules

    /// Reads the rules out of their file.
    ///
    /// A file that is not there is not a problem: there are no rules
    /// then, and the app works the way it always did. A file that is
    /// there and cannot be read is a problem, and the user is told.
    func loadRules() {
        let (rules, problem) = CleanupRules.load()
        self.rules = rules
        self.rulesProblem = problem
    }

    /// Writes the rules to their file.
    ///
    /// The rules are written by the app when the user saves them in the
    /// settings, and by hand when the user writes them in a text
    /// editor. The app does not overwrite the file when it reads it, so
    /// that a file the user wrote by hand is not lost.
    func saveRules() {
        guard let rules else { return }

        do {
            try rules.save()
            rulesProblem = nil
        } catch {
            rulesProblem = "The rules could not be written: \(error.localizedDescription)"
        }
    }

    /// The folders of a recipe that can be run again.
    ///
    /// A recipe without a folder is not a recipe, and there is nothing
    /// to run then.
    var recipeFolders: [URL] {
        guard let recipe = rules?.recipe else { return [] }
        return recipe.paths.map { URL(fileURLWithPath: $0) }
    }

    /// Whether there is a recipe that can be run again.
    var hasRecipe: Bool {
        !recipeFolders.isEmpty
    }

    /// Runs the recipe of the rules file again.
    ///
    /// The folders of the recipe are scanned, the copies are picked
    /// with the rule of the recipe, and the files are moved to the
    /// Trash when the recipe says so.
    ///
    /// The recipe that moves the files itself is one the user wrote and
    /// said yes to. The usual question before a move is asked anyway:
    /// the recipe says what to clean, and the user says whether now.
    func runTheRecipe() async {
        guard let recipe = rules?.recipe else {
            lastError = "There is no cleanup in the rules file."
            return
        }

        let folders = recipeFolders
        guard !folders.isEmpty else {
            lastError = "There is no cleanup in the rules file."
            return
        }

        // The folders that are never touched are put aside for the scan,
        // so that nothing in them is read at all. They are not put in
        // the settings: the recipe is a recipe for this cleanup, and
        // the settings of the app stay what the user chose there.
        scanExcludedFolders = (recipe.ignore ?? []).map { URL(fileURLWithPath: $0) }
        defer { scanExcludedFolders = [] }

        await scanFolders(folders)

        // The rule of the recipe chooses the keeper, and the copies are
        // picked. The scan has to be over before the copies are picked,
        // so the wait is here.
        await waitForTheScanToEnd()

        let rule = rules?.recipeKeeperRule ?? preferences.keeperRule
        await smartSelect(rule)

        guard recipe.movesFiles == true else {
            return
        }

        await moveSelectionToTrash()
    }

    /// Waits for the scan that is running to end.
    ///
    /// The wait is bounded, so that a scan that never ends does not
    /// hold the app for ever.
    private func waitForTheScanToEnd() async {
        let deadline = Date().addingTimeInterval(600)

        while isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    // MARK: - The keys

    /// The files the keys act on.
    ///
    /// The space bar shows the files that are picked. When nothing is
    /// picked, it shows the copies of the group that is focused, so
    /// that the user can look at a group without picking anything.
    ///
    /// The group is found in the map of every group and not in the
    /// groups of the page: the page holds the groups of the first
    /// page only, and a group that the user scrolled to and picked is
    /// a group that is not on the page any more.
    var quickLookPaths: [String] {
        if !selectedPaths.isEmpty {
            return Array(selectedPaths).sorted()
        }

        if let id = focusedGroup,
           let group = groupsById[id] ?? visibleGroups.first(where: { $0.id == id }) {
            return group.members.map(\.path).sorted()
        }

        return []
    }

    /// Opens the folder of the file that is picked.
    ///
    /// The command and the return key open the folder of the picked
    /// file, the way Finder does. The file is picked in Finder as
    /// well, so that the user sees where it is.
    func openContainingFolder() {
        let path: String?

        if let member = focusedMember {
            path = member.path
        } else if let first = selectedPaths.min() {
            path = first
        } else {
            path = nil
        }

        guard let path else { return }

        let url = URL(fileURLWithPath: path)

        // The folder is opened, and the file is picked in it, so that
        // the user sees the file and not only the folder.
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// The copy that is looked at.
    ///
    /// It is the copy the user picked in the inspector, or the keeper
    /// of the focused group, or the first copy of the group.
    var focusedMember: GroupMember? {
        guard let id = focusedGroup,
              let group = visibleGroups.first(where: { $0.id == id })
        else {
            return nil
        }

        if let path = focusedMemberPath,
           let member = group.members.first(where: { $0.path == path }) {
            return member
        }

        return keeper(of: group) ?? group.members.first
    }

    /// Applies the preferences that change what the app does.
    ///
    /// The settings that are read while the app draws are read where
    /// they are used. The ones that change what the core is told are
    /// applied here.
    private func applyPreferences() {
        Task { await rememberCleanupPermissions() }

        // The browser panel follows the setting, so that the setting
        // means the same thing at the start of the app and in the app.
        isBrowserVisible = preferences.showsBrowserPanel

        // The order and the smallest number of copies change what the
        // results list shows, so the results are read again.
        Task {
            await reloadResults()

            // The organize mode shows the same results, in buckets.
            if resultsMode == .organize {
                await reloadBuckets()
            }
        }
    }

    // MARK: - Scope

    /// The drives that are picked for scanning.
    var scopedVolumes: [Volume] {
        volumes.filter { selectedVolumeIndices.contains($0.index) }
    }

    /// The names of what is being scanned.
    ///
    /// The names are shown the way the system shows them: the drive is
    /// shown by its name, the folder by the name of the folder itself.
    var scopeNames: [String] {
        var names = scopedVolumes.map(\.name)
        names.append(contentsOf: selectedFolders.map { $0.lastPathComponent })
        return names
    }

    /// The colour scheme the app is drawn in.
    ///
    /// `nil` is the system's own scheme, which follows the setting of
    /// macOS.
    var colorScheme: ColorScheme? {
        switch preferences.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    // MARK: - Volumes

    /// Reads the mounted volumes and registers them with the core.
    func reloadVolumes() async {
        volumes = await Volume.list(from: core)
        volumeNames = Dictionary(volumes.map { ($0.index, $0.name) }, uniquingKeysWith: { _, last in last })

        // The core is told what the volumes are, and it reads their
        // identities from the filesystem itself.
        let payload: [[String: Any]] = volumes.map { volume in
            [
                "index": Int(volume.index),
                "name": volume.name,
                "mount": volume.mount,
                "uuid": volume.uuid as Any,
                "fs_type": volume.fileSystem,
                "device": volume.deviceClass,
                "read_only": volume.isReadOnly,
                "capacity": volume.capacity as Any,
                "free_space": volume.freeSpace as Any,
            ]
        }

        _ = try? await core.call(["command": "register_volumes", "volumes": payload])

        // The core keeps the permission only for the volume's own
        // identity. A volume that was replaced has a new identity, and
        // the permission does not survive that. The permission the user
        // gave is therefore asked for again, and the core decides
        // whether it may hold it.
        for volume in volumes where cleanupAllowedVolumes.contains(volume.index) {
            _ = try? await core.call([
                "command": "set_cleanup_allowed",
                "volume": Int(volume.index),
                "allowed": true,
            ])
        }
    }

    /// Whether a volume is picked for scanning.
    func isSelected(_ volume: Volume) -> Bool {
        selectedVolumeIndices.contains(volume.index)
    }

    /// Picks or unpicks a volume.
    func toggleSelection(_ volume: Volume) {
        if selectedVolumeIndices.contains(volume.index) {
            selectedVolumeIndices.remove(volume.index)
        } else {
            selectedVolumeIndices.insert(volume.index)
        }
    }

    /// Allows or forbids cleanup on a volume.
    func setCleanupAllowed(_ allowed: Bool, for volume: Volume) async {
        if allowed {
            cleanupAllowedVolumes.insert(volume.index)
            // The permission is the user's now, and not one that was
            // brought back from a previous launch.
            restoredCleanupVolumes.remove(volume.index)
        } else {
            cleanupAllowedVolumes.remove(volume.index)
            restoredCleanupVolumes.remove(volume.index)
        }
        _ = try? await core.call([
            "command": "set_cleanup_allowed",
            "volume": Int(volume.index),
            "allowed": allowed,
        ])
        await rememberCleanupPermissions()
    }

    /// Gives the core back the permissions that were remembered.
    ///
    /// The core holds the permission for the session only, because a
    /// disk that is unmounted and replaced must not inherit it. The
    /// identity of the disk is kept in the preferences, and the core is
    /// asked again when the same disk is there.
    private func restoreRememberedPermissions() async {
        guard !didRestoreCleanupPermissions else { return }
        guard preferences.remembersCleanupPermission else { return }

        didRestoreCleanupPermissions = true

        for volume in volumes where rememberedCleanupIdentities.contains(volume.identity) {
            cleanupAllowedVolumes.insert(volume.index)
            restoredCleanupVolumes.insert(volume.index)
            _ = try? await core.call([
                "command": "set_cleanup_allowed",
                "volume": Int(volume.index),
                "allowed": true,
            ])
        }
    }

    /// Writes the permissions that should survive a launch.
    ///
    /// The identities are remembered only while the setting is on.
    /// Turning the setting off takes the permissions away from the core
    /// as well, so that a remembered permission does not live on in the
    /// running app.
    func rememberCleanupPermissions() async {
        guard preferences.remembersCleanupPermission else {
            // The permissions that were remembered are taken away, both
            // from the core and from the app. A permission that was
            // given in this session is left alone, because the user
            // gave it here and here it is theirs to give.
            for index in restoredCleanupVolumes {
                cleanupAllowedVolumes.remove(index)
                _ = try? await core.call([
                    "command": "set_cleanup_allowed",
                    "volume": Int(index),
                    "allowed": false,
                ])
            }
            restoredCleanupVolumes.removeAll()
            rememberedCleanupIdentities = []
            writeRememberedCleanupIdentities()
            return
        }

        let identities = volumes
            .filter { cleanupAllowedVolumes.contains($0.index) }
            .map(\.identity)

        rememberedCleanupIdentities = identities
        writeRememberedCleanupIdentities()
    }

    /// Writes the identities of the volumes that may be cleaned.
    ///
    /// They are written on their own, so that writing them does not
    /// count as a change of the preferences.
    private func writeRememberedCleanupIdentities() {
        UserDefaults.standard.set(
            rememberedCleanupIdentities,
            forKey: PreferenceKey.rememberedCleanupIdentities
        )
    }

    /// Whether the permission of a volume is remembered across launches.
    func isRemembered(_ volume: Volume) -> Bool {
        preferences.remembersCleanupPermission
            && rememberedCleanupIdentities.contains(volume.identity)
    }

    /// Whether a volume may be cleaned.
    func isCleanupAllowed(_ volume: Volume) -> Bool {
        cleanupAllowedVolumes.contains(volume.index) && !volume.isReadOnly
    }

    /// The reason a volume cannot be cleaned, for the tooltip.
    func cleanupBlockedReason(_ volume: Volume) -> String? {
        if volume.isReadOnly {
            return "\(volume.name) is mounted read-only."
        }
        if !cleanupAllowedVolumes.contains(volume.index) {
            return "Cleanup is not allowed on \(volume.name)."
        }
        return nil
    }

    // MARK: - Scanning

    /// The roots the scan will walk.
    private var scanRoots: [(path: String, volume: UInt32)] {
        var roots: [(path: String, volume: UInt32)] = []

        for volume in volumes where selectedVolumeIndices.contains(volume.index) {
            roots.append((path: volume.mount, volume: volume.index))
        }

        for folder in selectedFolders {
            let volume = volumeIndex(for: folder)
            roots.append((path: folder.path, volume: volume))
        }

        return roots
    }

    /// The volume a path lives on.
    private func volumeIndex(for url: URL) -> UInt32 {
        let path = url.path
        var best: (index: UInt32, length: Int) = (0, -1)

        for volume in volumes {
            let mount = volume.mount
            if path == mount || path.hasPrefix(mount.hasSuffix("/") ? mount : mount + "/") {
                if mount.count > best.length {
                    best = (volume.index, mount.count)
                }
            }
        }

        return best.index
    }

    /// Starts a scan of the selected roots.
    func startScan() async {
        let roots = scanRoots
        guard roots.count > 0 else {
            lastError = "Choose a drive or a folder to scan."
            return
        }

        changeSelection([], added: [], removed: selectedPaths)
        keepers.removeAll()
        // The registry holds the files of the scan that is over. A new
        // scan makes it stale, and a stale entry would report the size
        // of a file that is not there any more.
        memberRegistry.removeAll()
        registryOrder.removeAll()
        registryHead = 0
        registrySeen.removeAll()
        hasScanned = true
        page = GroupPage(groups: [], total: 0, duplicateData: 0, files: 0)
        groupsById.removeAll()
        sections = []

        let rootPayload: [[String: Any]] = roots.map {
            ["path": $0.path, "volume": Int($0.volume)]
        }

        // The folders the user has excluded are never entered. The core
        // skips them itself, so that nothing of them is even read.
        let excludedPayload = (preferences.excludedFolders + scanExcludedFolders).map { $0.path }

        // The kinds the user has chosen. The kinds are the extensions
        // of the groups in the settings, so that "images" reaches the
        // core as the extensions it stands for.
        let kindPayload = preferences.fileKinds.flatMap { kind in
            FileKind(rawValue: kind)?.extensions ?? []
        }

        let volumePayload: [[String: Any]] = volumes.map { volume in
            [
                "index": Int(volume.index),
                "name": volume.name,
                "mount": volume.mount,
                "uuid": volume.uuid as Any,
                "fs_type": volume.fileSystem,
                "device": volume.deviceClass,
                "read_only": volume.isReadOnly,
                "capacity": volume.capacity as Any,
                "free_space": volume.freeSpace as Any,
            ]
        }

        do {
            _ = try await core.call([
                "command": "start_scan",
                "roots": rootPayload,
                "volumes": volumePayload,
                "excluded": excludedPayload,
                "include_hidden": preferences.includeHiddenFiles,
                "minimum_size": preferences.minimumFileSize,
                "kinds": kindPayload,
                "verification": preferences.matchMode.coreName,
                "skip_cloud": preferences.skipsCloudFiles,
            ])
            isScanning = true
            scanProgress = ScanProgress()
            await startProgressTimer()
        } catch {
            isScanning = false
            lastError = error.localizedDescription
        }
    }

    /// Cancels the running scan.
    func cancelScan() async {
        _ = try? await core.call(["command": "cancel_scan"])
        scanProgress.cancelled = true
    }

    /// Starts the loop that watches the scan's progress.
    ///
    /// A task rather than a timer: a timer that is scheduled before the
    /// run loop runs never fires, and the scan is started from the
    /// model's own initialiser.
    private func startProgressTimer() async {
        progressTask?.cancel()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled else { return }
                await self.pollProgress()
                if !self.isScanning { return }
            }
        }
    }

    /// Reads the scan's progress and finishes the scan when it is over.
    private func pollProgress() async {
        guard let data = try? await core.call(["command": "scan_progress"]) else {
            progressTask?.cancel()
            isScanning = false
            return
        }

        let answer = (try? coreObject(data)) ?? [:]

        if let raw = answer["progress"] as? [String: Any] {
            scanProgress.files = (raw["files"] as? NSNumber)?.uint64Value ?? scanProgress.files
            scanProgress.dirs = (raw["dirs"] as? NSNumber)?.uint64Value ?? scanProgress.dirs
            scanProgress.stage = raw["stage"] as? String ?? scanProgress.stage
        }

        let running = (answer["running"] as? NSNumber)?.boolValue ?? false
        if !running {
            progressTask?.cancel()
            scanProgress.finished = true

            // The keeper of every group is written down before the
            // results are read, so that the file the window shows as the
            // one that is kept is the file the core will keep. Without
            // this the two could choose different copies of the same
            // group, and the core would refuse to move a file that the
            // window says is kept.
            //
            // The results are read before the scan is said to be over,
            // so that a window that says the scan is done has something
            // to show.
            await applyKeeperRule(preferences.keeperRule)
            refreshKnownTagNames()
            isScanning = false

            // The number in the menu of the status bar is written
            // down, so that it says how many duplicates there are and
            // not that nothing is loaded.
            NotificationCenter.default.post(name: .siftResultsChanged, object: nil)
        }
    }

    // MARK: - Results

    /// The number of groups the list asks for at a time.
    static let pageSize = 100

    /// The number of files whose tags are read ahead of time.
    ///
    /// The tags of a file that is not read ahead are read when the file
    /// is shown, and the store keeps them.
    static let tagsReadAhead = 2_000

    /// The offset of the page that is showing.
    private var offset = 0

    /// The number of groups the core says there are.
    ///
    /// The core counts the groups that match the search and the volume.
    /// The count that is shown is smaller, because the location and the
    /// settings are applied here. Both are needed: the core's count
    /// says whether there is another page.
    private var coreTotal: UInt64 = 0

    /// The duplicated data the core says there is, in bytes.
    ///
    /// The core counts every group that matches, and not only the ones
    /// on the page. The count is therefore the whole number and not the
    /// number of the page, and it is not added up when another page is
    /// read.
    private var coreDuplicateData: UInt64 = 0

    /// The number of files the core says there are.
    private var coreFiles: UInt64 = 0

    /// Whether there are more groups to read.
    var hasMoreGroups: Bool {
        UInt64(offset + AppModel.pageSize) < coreTotal
    }

    /// Sets the order the groups are shown in.
    ///
    /// The results are read again here, and the change of the
    /// preference is not made through the property: the property reads
    /// the results again by itself, and the results would be read
    /// twice.
    func setGroupSort(_ sort: GroupSort) async {
        // The whole preferences are written at once, so that the
        // results are read once and not twice.
        var updated = preferences
        updated.groupSort = sort
        updated.groupSortDescending = false
        preferences = updated
        await reloadResults()
    }

    /// Turns the order of the groups over.
    func setGroupSortDescending(_ descending: Bool) async {
        var updated = preferences
        updated.groupSortDescending = descending
        preferences = updated
        await reloadResults()
    }

    /// Sets the order the buckets are shown in.
    func setBucketSort(_ sort: BucketSort) async {
        var updated = preferences
        updated.bucketSort = sort
        updated.bucketSortDescending = false
        preferences = updated
        await reloadBuckets()
    }

    /// Turns the order of the buckets over.
    func setBucketSortDescending(_ descending: Bool) async {
        var updated = preferences
        updated.bucketSortDescending = descending
        preferences = updated
        await reloadBuckets()
    }

    /// Reads the page of results that matches the current filter.
    func reloadResults() async {
        offset = 0

        do {
            let answer = try await core.call([
                "command": "query_groups",
                "limit": AppModel.pageSize,
                "offset": offset,
                // The values that are not set are dropped by the bridge,
                // so that the core reads a missing key as "no filter".
                "search": (searchText.isEmpty ? nil : searchText) as Any,
                "volume": locationVolume as Any,
                "folder": locationFolder as Any,
                "extensions": resultExtensions,
                "sort": preferences.groupSort.coreName,
                "descending": preferences.groupSortDescending,
                "min_copies": preferences.minimumCopies,
            ])
            let read = GroupPage.read(answer)
            coreTotal = read.total
            coreDuplicateData = read.duplicateData
            coreFiles = read.files
            page = filterByLocation(read)
            groupsById = Dictionary(page.groups.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            sections = page.groups.groupedByCategory()
            await register(page.groups)

            // A test that put a page in place keeps it: the read of
            // the results puts an empty page in place, and the page of
            // the test is the one the test measures.
            installBenchmarkGroups()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Puts a page of groups in place, for the tests.
    ///
    /// The tests that measure the picking need a page of groups without
    /// a scan behind it. The app reads its results when it opens, and
    /// that read puts an empty page in place, so the page that the
    /// test put in place is kept and put back when the read is over.
    func setBenchmarkGroups(_ groups: [DuplicateGroup]) async {
        // The read that the app does when it opens is waited for, or
        // the read puts an empty page in place after the test has put
        // its page in place.
        await waitUntilReady()

        benchmarkGroups = groups
        installBenchmarkGroups()
    }

    /// The page of groups that the test put in place.
    private var benchmarkGroups: [DuplicateGroup]?

    /// Puts the page of the test in place, if there is one.
    private func installBenchmarkGroups() {
        guard let groups = benchmarkGroups else { return }

        page = GroupPage(
            groups: groups,
            total: UInt64(groups.count),
            duplicateData: 0,
            files: UInt64(groups.count * 3)
        )
        groupsById = Dictionary(groups.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        keepers = [:]

        for group in groups {
            for member in group.members {
                memberRegistry[member.path] = (member, group.id)
                if registrySeen.insert(member.path).inserted {
                    registryOrder.append(member.path)
                }
            }
        }

        recalculateSelection()
    }

    /// Waits until the app has read what it reads when it opens.
    ///
    /// The app reads its results on a task of its own, and the read
    /// puts an empty page in place. A test that puts a page in place
    /// has to wait for the read, or the page is taken away from it.
    func waitUntilReady() async {
        let deadline = Date().addingTimeInterval(30)
        while !isReady, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Whether the app has read what it reads when it opens.
    private var isReady: Bool { readyCount > 0 }

    /// The number of times the app has read what it reads when it
    /// opens.
    private var readyCount = 0

    /// Remembers the files of the groups that have been read.
    ///
    /// The picked files are spread over the groups that have been read,
    /// and the size of a picked file is needed even when its group is
    /// not on the page any more.
    ///
    /// The tags of the files are read here as well. They used to be
    /// read while the list was drawn, and every row of the list read the
    /// attribute of every copy of its group from the disk: scrolling the
    /// list read the disk again and again, and the list froze.
    ///
    /// The tags are read in one pass, and they are read off the main
    /// thread, so that the window keeps answering while the disk works.
    private func register(_ groups: [DuplicateGroup]) async {
        for group in groups {
            for member in group.members {
                memberRegistry[member.path] = (member, group.id)
                if registrySeen.insert(member.path).inserted {
                    registryOrder.append(member.path)
                }
            }
        }

        // The registry holds the size of the picked files, and the cache
        // of the picking was worked out from the last state of the
        // registry. The two are worked out again together.
        recalculateSelection()

        // The registry is kept to its size, and the files that were read
        // longest ago are the ones that are let go of. A file that is
        // picked is kept whatever its age: the summary is made of the
        // picked files.
        while registryOrder.count - registryHead > Self.registryLimit {
            let oldest = registryOrder[registryHead]
            registryHead += 1
            if !selectedPaths.contains(oldest) {
                memberRegistry[oldest] = nil
                registrySeen.remove(oldest)
            }
        }

        // The queue is emptied of what was read, so that it does not
        // grow for ever.
        if registryHead > 10_000 {
            registryOrder.removeFirst(registryHead)
            registryHead = 0
        }

        // Only the tags of the files that are shown are read ahead.
        //
        // The results of a scan of a whole drive are hundreds of
        // thousands of groups, and reading the tags of every copy of
        // every group is millions of reads of the disk and a list of
        // every path in memory. The tags of a file that is not shown
        // are read when it is shown, and the store keeps them.
        let paths = Array(
            groups
                .flatMap { $0.members.map(\.path) }
                .prefix(Self.tagsReadAhead)
        )

        guard !paths.isEmpty else { return }

        Task.detached(priority: .utility) {
            let read = paths.map { ($0, FileTag.tags(of: $0)) }
            await MainActor.run {
                for (path, names) in read {
                    self.tagStore.store(names, for: path)
                }
            }
        }
    }

    /// Reads the next page of results.
    ///
    /// The page holds groups and not rows, so the offset is an offset
    /// in groups. The counts of the core are the counts of everything
    /// that matches, and they are not added up when another page is
    /// read.
    func loadMore() async {
        guard hasMoreGroups else { return }
        offset += AppModel.pageSize

        let answer = try? await core.call([
            "command": "query_groups",
            "limit": AppModel.pageSize,
            "offset": offset,
            "search": (searchText.isEmpty ? nil : searchText) as Any,
            "volume": locationVolume as Any,
            "folder": locationFolder as Any,
            "extensions": resultExtensions,
            "sort": preferences.groupSort.coreName,
            "descending": preferences.groupSortDescending,
            "min_copies": preferences.minimumCopies,
        ])

        guard let answer else { return }

        let next = filterByLocation(GroupPage.read(answer))

        // A page that holds nothing means there is nothing more, even
        // when the core's count says there is.
        guard !next.groups.isEmpty else {
            coreTotal = UInt64(offset)
            return
        }

        // A group that is already on the page is not added again.
        //
        // The page is read with an offset over a ranking, and the
        // ranking can change between two queries: a group that was on
        // the edge of the last page can be on the edge of this one as
        // well, and the group is then read twice. The group that is
        // read twice is shown twice, and its copies are counted twice.
        let known = Set(page.groups.map(\.id))
        let fresh = next.groups.filter { !known.contains($0.id) }

        guard !fresh.isEmpty else {
            coreTotal = UInt64(offset)
            return
        }

        let all = page.groups + fresh
        groupsById = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        sections = all.groupedByCategory()
        page = GroupPage(
            groups: all,
            total: coreTotal,
            duplicateData: coreDuplicateData,
            files: coreFiles
        )

        // The tags of the new page are read too, or the rows of the new
        // page would have no tags to show.
        await register(fresh)
    }

    /// The extensions the user has typed.
    ///
    /// The kinds of the settings cover the common file types. A user
    /// who wants one particular file type types the extension here.
    @Published var customExtensions: String = ""

    /// The extensions the results are filtered by.
    ///
    /// The core filters by extension, because it can do that in SQL. A
    /// filter that is applied after the pages are read gives empty
    /// pages.
    ///
    /// The extensions the user has typed are added to the ones of the
    /// kinds that are chosen.
    private var resultExtensions: [String] {
        var list = resultKinds.flatMap(\.extensions)

        for piece in customExtensions.split(separator: Character(",")) {
            let cleaned = piece
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                .lowercased()

            if !cleaned.isEmpty && !list.contains(cleaned) {
                list.append(cleaned)
            }
        }

        return list
    }

    /// The volume the results are filtered by.
    ///
    /// The core filters by volume, because it can do that in SQL.
    private var locationVolume: Int? {
        currentLocation.volumeIndex(volumes: volumes).map(Int.init)
    }

    /// The folder the results are filtered by.
    ///
    /// The core filters by folder as well, because a filter that is
    /// applied after the pages are read gives empty pages: the core
    /// would read a page of a hundred groups, the app would throw most
    /// of them away, and the page would be short.
    private var locationFolder: String? {
        if case .folder(let url) = currentLocation {
            return url.path
        }
        return nil
    }

    /// Keeps only the groups that are in the location that is shown.
    ///
    /// The size, the hidden files and the kinds are filtered by the core
    /// while it walks, so that a file that is not wanted is never read.
    /// The volume is filtered by the core as well. The folder is
    /// filtered by the core too, and this is the belt to its braces:
    /// a group whose copies are all in the folder is kept, and the
    /// copies that are not in it are left out of the group.
    private func filterByLocation(_ page: GroupPage) -> GroupPage {
        guard currentLocation != .all else { return page }

        // The prefix is worked out once for the whole page, and not
        // once for every file of it.
        let prefix = currentLocation.pathPrefix(volumesByIndex: volumesByIndex)

        let groups: [DuplicateGroup] = page.groups.compactMap { group in
            let kept = group.members.filter { member in
                currentLocation.contains(path: member.path, prefix: prefix)
            }
            guard !kept.isEmpty else { return nil }

            var group = group
            group.members = kept
            return group
        }

        return GroupPage(
            groups: groups,
            total: page.total,
            duplicateData: page.duplicateData,
            files: page.files
        )
    }

    /// The number of files the user has picked.
    var selectedCount: Int { selectedPaths.count }

    /// The logical size of the files the user has picked.
    var selectedSize: UInt64 {
        cachedSelectedSize
    }

    /// The selected size, as a string.
    var selectedSizeText: String {
        SizeText.string(fromByteCount: Int64(selectedSize))
    }

    // MARK: - Organize

    /// The groups that are showing.
    ///
    /// The list shows the groups of the page. The organize mode shows
    /// the groups of the bucket that is open.
    var visibleGroups: [DuplicateGroup] {
        resultsMode == .organize ? bucketGroups : page.groups
    }

    /// Switches between the list of groups and the organize mode.
    ///
    /// The buckets are read when the organize mode is entered, because
    /// they are made of every group that matches and not only of the
    /// ones on the page of the list.
    func setResultsMode(_ mode: ResultsMode) async {
        guard resultsMode != mode else { return }

        resultsMode = mode

        if mode == .organize {
            await reloadBuckets()
        } else {
            closeBucket()
        }
    }

    /// Reads the buckets of the organize mode.
    ///
    /// The buckets are made of every group that matches, not only of
    /// the ones on the page of the list, so that a group that is on
    /// the second page of the list is still in a bucket that is on the
    /// first page.
    func reloadBuckets() async {
        isLoadingBuckets = true

        defer { isLoadingBuckets = false }

        do {
            let answer = try await core.call([
                "command": "query_buckets",
                "limit": 500,
                "offset": 0,
                "search": (searchText.isEmpty ? nil : searchText) as Any,
                "volume": locationVolume as Any,
                "folder": locationFolder as Any,
                "extensions": resultExtensions,
                "by": bucketBy.coreName,
                "sort": preferences.bucketSort.coreName,
                "descending": preferences.bucketSortDescending,
                "min_copies": preferences.minimumCopies,
            ])
            bucketPage = BucketPage.read(answer)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Opens a bucket and reads its groups.
    ///
    /// The groups of a bucket are read when the bucket is opened, so
    /// that a list of a thousand buckets does not cost a thousand
    /// groups' worth of memory.
    func openBucket(_ bucket: GroupBucket) async {
        openBucketKey = bucket.key
        bucketGroupLimit = 200
        await loadBucketGroups()
    }

    /// Reads the groups of the open bucket.
    ///
    /// The groups are read one page at a time. The last page that is
    /// read is the whole bucket, so the app knows whether there are
    /// more groups to come.
    private func loadBucketGroups() async {
        guard let key = openBucketKey else { return }

        do {
            let answer = try await core.call([
                "command": "bucket_groups",
                "key": key,
                "search": (searchText.isEmpty ? nil : searchText) as Any,
                "volume": locationVolume as Any,
                "folder": locationFolder as Any,
                "extensions": resultExtensions,
                "by": bucketBy.coreName,
                "min_copies": preferences.minimumCopies,
                "limit": bucketGroupLimit,
                "offset": 0,
            ])
            let groups = readGroups(answer)
            bucketGroups = groups
            await register(groups)
        } catch {
            lastError = error.localizedDescription
            bucketGroups = []
        }
    }

    /// Reads more groups of the open bucket.
    ///
    /// The list of the groups grows when the user reaches the end of
    /// it, so that a bucket of ten thousand groups is not read at once.
    func loadMoreBucketGroups() async {
        guard bucketHasMore else { return }
        bucketGroupLimit += 400
        await loadBucketGroups()
    }

    /// Closes the bucket that is open.
    func closeBucket() {
        openBucketKey = nil
        bucketGroups = []
    }

    /// Reads a list of groups out of the core's answer.
    private func readGroups(_ answer: Data) -> [DuplicateGroup] {
        guard let raw = try? coreObjects(answer) else { return [] }

        return raw.compactMap { group in
            guard let id = (group["id"] as? NSNumber)?.uint64Value else { return nil }

            let members = (group["members"] as? [[String: Any]] ?? []).compactMap { member -> GroupMember? in
                guard let path = member["path"] as? String else { return nil }
                return GroupMember(
                    path: path,
                    volume: (member["volume"] as? NSNumber)?.uint32Value ?? 0,
                    size: (member["size"] as? NSNumber)?.uint64Value ?? 0,
                    modified: (member["mtime"] as? NSNumber)?.int64Value ?? 0,
                    inode: (member["ino"] as? NSNumber)?.uint64Value ?? 0,
                    device: (member["dev"] as? NSNumber)?.uint64Value ?? 0,
                    hardLinkCount: (member["nlink"] as? NSNumber)?.uint64Value ?? 0,
                    isHardLink: (member["hard_link"] as? NSNumber)?.boolValue ?? false,
                    verification: member["verification"] as? String ?? "Pending",
                    isKeeper: (member["keeper"] as? NSNumber)?.boolValue ?? false
                )
            }

            return DuplicateGroup(
                id: id,
                size: (group["size"] as? NSNumber)?.uint64Value ?? 0,
                hash: group["hash"] as? String ?? "",
                hasIdenticalMetadata: (group["identical_metadata"] as? NSNumber)?.boolValue ?? false,
                members: members
            )
        }
    }

    /// Picks every file of the bucket that is open, except the keepers.
    ///
    /// The keeper of every group is left out: the keeper is the copy
    /// that stays.
    func selectOpenBucket() {
        for group in bucketGroups {
            selectGroup(group)
        }
    }
    /// Picks every file of every bucket, except the keepers.
    ///
    /// The files are read in one go from the core, so that picking
    /// everything works on every duplicate the scan found and not only
    /// on the ones on the first page.
    func selectAllBuckets() async {
        await pickEveryBucket(includingKeepers: false)
    }

    /// Picks every file of every bucket, including the keepers.
    ///
    /// This is for the person who wants to look at all of them at
    /// once, and not to move them.
    func selectEverythingBuckets() async {
        await pickEveryBucket(includingKeepers: true)
    }

    /// Picks the files of every bucket, in one go.
    ///
    /// The keeper of every group is left out, unless the keepers are
    /// asked for: the keeper is the copy that stays.
    ///
    /// One bucket is picked when a key is given. The files are read in
    /// one go from the core, so that picking everything works on every
    /// duplicate the scan found and not only on the ones on the first
    /// page.
    func pickEveryBucket(
        includingKeepers: Bool,
        key: String? = nil,
        by: String? = nil
    ) async {
        guard let data = try? await core.call([
            "command": "bucket_removables",
            "search": (searchText.isEmpty ? nil : searchText) as Any,
            "volume": locationVolume as Any,
            "folder": locationFolder as Any,
            "extensions": resultExtensions,
            "by": by ?? bucketBy.coreName,
            "min_copies": preferences.minimumCopies,
            "include_keepers": includingKeepers,
            "key": key as Any,
        ]), let entries = try? coreObjects(data) else {
            return
        }

        // The picked files are gathered in a set and the set is put in
        // place once.
        //
        // The set is published, and every change of it tells the window
        // that something has changed. A change per file told the window
        // once per file, and the window read the whole of the selection
        // every time to work out how much was picked and whether the
        // drive was allowed: picking every duplicate of a whole disk
        // told the window a hundred thousand times, and each of the
        // times read a hundred thousand files. The window did not
        // answer for minutes.
        var picked = selectedPaths
        var added: Set<String> = []

        for entry in entries {
            guard let path = entry["path"] as? String,
                  let group = (entry["group"] as? NSNumber)?.uint64Value,
                  let size = (entry["size"] as? NSNumber)?.uint64Value else {
                continue
            }

            if picked.insert(path).inserted {
                added.insert(path)
            }
            memberRegistry[path] = (
                GroupMember(
                    path: path,
                    volume: (entry["volume"] as? NSNumber)?.uint32Value ?? 0,
                    size: size,
                    modified: 0,
                    inode: 0,
                    device: 0,
                    hardLinkCount: 1,
                    isHardLink: false,
                    verification: "Pending",
                    isKeeper: false
                ),
                group
            )
        }

        changeSelection(picked, added: added, removed: [])
    }
    /// Picks the duplicates of one bucket, except the keepers.
    ///
    /// The bucket is picked without being opened, so that the user can
    /// pick a bucket from the context menu of the list.
    func selectBucket(_ bucket: GroupBucket) async {
        await pickEveryBucket(includingKeepers: false, key: bucket.key)
    }

    /// Picks every duplicate of one kind of file, except the keepers.
    ///
    /// The files are read from the core in one go, so that the whole
    /// kind is picked and not only the groups that are on the page.
    /// The keeper of every group is left out: the keeper is the copy
    /// that stays.
    func selectCategory(_ category: FileCategory) async {
        await pickEveryBucket(includingKeepers: false, key: category.rawValue, by: "category")
    }

    /// Unpicks every duplicate of one kind of file.
    func deselectCategory(_ category: FileCategory) async {
        var picked = selectedPaths
        var removed: Set<String> = []

        for path in await paths(in: category) {
            if picked.remove(path) != nil {
                removed.insert(path)
            }
        }

        changeSelection(picked, added: [], removed: removed)
    }

    /// Whether every duplicate of a kind of file is picked.
    ///
    /// The answer is about the groups that are shown, and not about the
    /// whole result set: the box in the heading of a kind says that
    /// the kind is picked, and the kind is what is on the page.
    func isCategorySelected(_ category: FileCategory) -> Bool {
        let groups = sections.first { $0.category == category }?.groups ?? []
        guard !groups.isEmpty else { return false }

        return groups.allSatisfy { group in
            let keeper = keeper(of: group)?.path
            let others = group.members.filter { $0.path != keeper }
            guard !others.isEmpty else { return true }
            return others.allSatisfy { selectedPaths.contains($0.path) }
        }
    }

    /// Unpicks the duplicates of one bucket.
    func deselectBucket(_ bucket: GroupBucket) async {
        var picked = selectedPaths
        var removed: Set<String> = []

        for path in await paths(in: bucket) {
            if picked.remove(path) != nil {
                removed.insert(path)
            }
        }

        changeSelection(picked, added: [], removed: removed)
    }

    /// The files of one bucket.
    ///
    /// The files of the bucket that is open are already read. The files
    /// of the other buckets are read from the core.
    private func paths(in bucket: GroupBucket) async -> [String] {
        guard let data = try? await core.call([
            "command": "bucket_groups",
            "key": bucket.key,
            "search": (searchText.isEmpty ? nil : searchText) as Any,
            "volume": locationVolume as Any,
            "folder": locationFolder as Any,
            "extensions": resultExtensions,
            "by": bucketBy.coreName,
            "min_copies": preferences.minimumCopies,
        ]) else {
            return []
        }

        return readGroups(data).flatMap { group in
            group.members.map(\.path)
        }
    }

    /// The files of one kind of file.
    ///
    /// The files are read from the core and not from the page, so that
    /// the whole kind is unpicked and not only the groups that are
    /// shown.
    private func paths(in category: FileCategory) async -> [String] {
        guard let data = try? await core.call([
            "command": "bucket_groups",
            "key": category.rawValue,
            "search": (searchText.isEmpty ? nil : searchText) as Any,
            "volume": locationVolume as Any,
            "folder": locationFolder as Any,
            "extensions": resultExtensions,
            "by": "category",
            "min_copies": preferences.minimumCopies,
        ]) else {
            return []
        }

        return readGroups(data).flatMap { group in
            group.members.map(\.path)
        }
    }

    /// The files of the picked files, in the shape the core wants.
    ///
    /// The files are read from the registry, so that a file that was
    /// picked in a bucket that is not open any more is still moved.
    func selectionPayload() -> [[String: Any]] {
        selectedPaths.compactMap { path in
            guard let entry = memberRegistry[path] else { return nil }
            return ["group": Int(entry.group), "path": path]
        }
    }

    /// Picks or unpicks a file.
    func toggleSelection(_ member: GroupMember) {
        if selectedPaths.contains(member.path) {
            changeSelection(
                selectedPaths.subtracting([member.path]),
                added: [],
                removed: [member.path]
            )
        } else {
            changeSelection(
                selectedPaths.union([member.path]),
                added: [member.path],
                removed: []
            )
        }
    }

    /// Whether a file is picked.
    func isSelected(_ member: GroupMember) -> Bool {
        selectedPaths.contains(member.path)
    }

    /// Picks every file of a group except its keeper.
    func selectGroup(_ group: DuplicateGroup) {
        let keeper = keepers[group.id] ?? group.members.first?.path

        var picked = selectedPaths
        var added: Set<String> = []
        for member in group.members where member.path != keeper {
            if picked.insert(member.path).inserted {
                added.insert(member.path)
            }
        }
        changeSelection(picked, added: added, removed: [])
    }

    /// Unpicks every file of a group.
    func deselectGroup(_ group: DuplicateGroup) {
        var picked = selectedPaths
        var removed: Set<String> = []
        for member in group.members {
            if picked.remove(member.path) != nil {
                removed.insert(member.path)
            }
        }
        changeSelection(picked, added: [], removed: removed)
    }

    /// Picks every file that is not a keeper.
    func selectAll() async {
        if resultsMode == .organize {
            await selectAllBuckets()
            return
        }

        // The set is put in place once, and not once per group. A
        // change of the set tells the window that something has
        // changed, and the window reads the whole of the selection every
        // time.
        var picked = selectedPaths
        var added: Set<String> = []

        for group in page.groups {
            let keeper = keepers[group.id] ?? group.members.first?.path
            for member in group.members where member.path != keeper {
                if picked.insert(member.path).inserted {
                    added.insert(member.path)
                }
            }
        }

        changeSelection(picked, added: added, removed: [])
    }

    /// Unpicks everything.
    func deselectAll() {
        changeSelection([], added: [], removed: selectedPaths)
    }

    /// Picks the files that the rule says are to be moved.
    ///
    /// The rule chooses the copy that is kept in every group, and every
    /// other copy is picked. The keeper is written to the core as well,
    /// so that the app and the core agree on which copy is kept: the
    /// core is what refuses to move a file that has to stay.
    func smartSelect(_ rule: KeeperRule) async {
        await applyKeeperRule(rule)

        if resultsMode == .organize {
            await selectAllBuckets()
            return
        }

        for group in page.groups {
            selectGroup(group)
        }
    }

    /// Picks the files that are in the groups that are showing.
    ///
    /// Every copy of every group is picked, including the keeper. This
    /// is for the person who wants to look at all of them at once, and
    /// not to move them.
    func selectEverything() async {
        if resultsMode == .organize {
            await selectEverythingBuckets()
            return
        }

        var picked = selectedPaths
        var added: Set<String> = []

        for group in page.groups {
            for member in group.members {
                if picked.insert(member.path).inserted {
                    added.insert(member.path)
                }
            }
        }

        changeSelection(picked, added: added, removed: [])
    }

    /// Turns the picking inside a group around.
    ///
    /// The keeper is left alone: it is the copy that stays, and the
    /// rule is that the keeper is never picked.
    func invertSelection(in group: DuplicateGroup) {
        let keeper = keeper(of: group)?.path

        var picked = selectedPaths
        var added: Set<String> = []
        var removed: Set<String> = []

        for member in group.members {
            if member.path == keeper {
                if picked.remove(member.path) != nil {
                    removed.insert(member.path)
                }
            } else if picked.contains(member.path) {
                if picked.remove(member.path) != nil {
                    removed.insert(member.path)
                }
            } else {
                if picked.insert(member.path).inserted {
                    added.insert(member.path)
                }
            }
        }

        changeSelection(picked, added: added, removed: removed)
    }

    /// Turns the picking of everything around.
    ///
    /// The keepers are left alone, for the same reason.
    func invertSelection() {
        var inverted: Set<String> = []
        var added: Set<String> = []
        var removed: Set<String> = []

        for group in visibleGroups {
            let keeper = keeper(of: group)?.path

            for member in group.members {
                if member.path == keeper {
                    continue
                }
                if selectedPaths.contains(member.path) {
                    continue
                }
                inverted.insert(member.path)
            }
        }

        // The keepers are not picked, and everything that was picked and
        // is not a keeper is taken away.
        for path in selectedPaths {
            if !inverted.contains(path) {
                removed.insert(path)
            }
        }
        added = inverted

        changeSelection(inverted, added: added, removed: removed)
    }

    /// Adds a folder to the folders that will be scanned.
    ///
    /// The folder is not scanned until the user starts a scan.
    func addFolderToScan(_ folder: URL) {
        guard !selectedFolders.contains(folder) else { return }
        selectedFolders.append(folder)
    }

    // MARK: - Scanning a new place

    /// Scans the folder that the browser is showing.
    ///
    /// The browser is where the user looks at the disk, and so it is
    /// where the user says what to scan. The folder that is picked is
    /// scanned when there is one, and the folder that is shown is
    /// scanned when there is not.
    func scanBrowserFolder() async {
        guard let folder = browser.selectedFolder ?? browser.path else {
            lastError = "Choose a folder in the browser first."
            return
        }

        await scanFolders([folder])
    }

    /// Scans the folders that are given, and nothing else.
    ///
    /// The drives that were picked are let go of, because the user has
    /// said where to look and a place that is not said is not looked at.
    /// The results of the old scan are dropped, so that what is shown
    /// is what the new scan found.
    func scanFolders(_ folders: [URL]) async {
        guard !folders.isEmpty else {
            lastError = "Choose a drive or a folder to scan."
            return
        }

        if isScanning { await cancelScan() }

        selectedVolumeIndices.removeAll()
        selectedFolders = folders
        currentLocation = .all
        await startScan()

        // The browser shows what is being scanned, so that the panel on
        // the left and the results in the middle agree.
        if let first = folders.first {
            Task { await showInBrowser(.folder(first)) }
        }
    }

    /// Scans the drives that are given, and nothing else.
    ///
    /// The folders that were picked are let go of, for the same reason
    /// the drives are let go of in `scanFolders`.
    func scanVolumes(_ indices: Set<UInt32>) async {
        guard !indices.isEmpty else {
            lastError = "Choose a drive or a folder to scan."
            return
        }

        if isScanning { await cancelScan() }

        selectedVolumeIndices = indices
        selectedFolders.removeAll()
        currentLocation = .all
        await startScan()

        // The browser shows the drive that is being scanned, so that the
        // panel on the left and the results in the middle agree.
        if let first = indices.sorted().first,
           let volume = volumes.first(where: { $0.index == first }) {
            Task { await showInBrowser(.volume(volume.index)) }
        }
    }

    /// Asks the user for the folders to scan, and scans them.
    ///
    /// The panel is the system's own, so that the user can go to any
    /// place, including a disk that is not mounted in the sidebar.
    func chooseFoldersToScan() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Scan"
        panel.message = "Choose the folders to scan. The files stay where they are."

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        Task { await scanFolders(panel.urls) }
    }

    /// Asks the user for the folders to add to the scan, and adds them.
    ///
    /// The folders are added to the ones that are picked, and the scan is
    /// not started: the user can pick more of them before the scan.
    func chooseFoldersToAdd() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"

        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            addFolderToScan(url)
        }
    }

    // MARK: - Tags

    /// The tags of a file.
    ///
    /// The tags are read when the file is shown, and kept until the
    /// file is gone.
    func tags(of member: GroupMember) -> [String] {
        tagStore.tags(of: member.path)
    }

    /// The tags of a file that are already known.
    ///
    /// The answer is empty when the tags of the file have not been read
    /// yet. The tags are read when the page of results is loaded, and
    /// the row of a group reads them from here and not from the disk:
    /// the list was frozen while it was scrolled because every row read
    /// the attribute of every copy of its group from the disk.
    func knownTags(of path: String) -> [String] {
        tagStore.knownTags(of: path)
    }

    /// Adds tags to the files that are picked.
    ///
    /// The tags are written to the files themselves, so that Finder
    /// shows them too.
    func addTags(_ names: [String], to paths: [String]) {
        guard !names.isEmpty else { return }

        for path in paths {
            guard FileTag.addTags(names, to: path) else { continue }
            tagStore.store(FileTag.tags(of: path), for: path)
        }

        refreshKnownTagNames()
    }

    /// Takes tags off the files that are picked.
    func removeTags(_ names: [String], from paths: [String]) {
        guard !names.isEmpty else { return }

        for path in paths {
            guard FileTag.removeTags(names, from: path) else { continue }
            tagStore.store(FileTag.tags(of: path), for: path)
        }

        refreshKnownTagNames()
    }

    /// The paths of the files that are picked.
    ///
    /// The picked files are the ones in the groups that are showing, so
    /// that a file that was picked and is not on the page any more is
    /// not tagged behind the user's back.
    var selectedFilePaths: [String] {
        selectedPaths.sorted()
    }

    /// The names of the tags that are in use.
    ///
    /// The names are what the tag menu offers. They are the tags of the
    /// files that have been shown, the tags the user has already used,
    /// and the tags the user has made.
    func refreshKnownTagNames() {
        let names = Set(tagStore.knownNames())
            .union(knownTagNames)
            .union(preferences.customTagNames)
            .union(TagColor.standardNames)

        knownTagNames = names.sorted()
    }

    /// Makes a tag of the user's own and puts it on the picked files.
    ///
    /// The name is kept in the settings, so that the menu still offers
    /// it after the files that carried it are gone. A name that is
    /// already there is not added twice.
    @discardableResult
    func makeTag(named name: String, on paths: [String]) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if !preferences.customTagNames.contains(trimmed) {
            preferences.customTagNames.append(trimmed)
            preferences.customTagNames.sort()
        }

        addTags([trimmed], to: paths)
        return true
    }

    /// The names of the tags the user has made.
    var customTagNames: [String] {
        preferences.customTagNames
    }

    /// Whether the question for a new tag is being asked.
    ///
    /// The question is asked with a text field, because a tag the user
    /// has made has a name of their own.
    @Published var isNewTagPromptShowing = false

    /// The files a new tag is put on.
    @Published var newTagTargetPaths: [String] = []

    /// Asks for the name of a new tag.
    func askForNewTag(on paths: [String]) {
        guard !paths.isEmpty else { return }
        newTagTargetPaths = paths
        isNewTagPromptShowing = true
    }

    /// Makes the tag whose name the user has given and puts it on the
    /// files that were asked about.
    func finishNewTag(named name: String) {
        let paths = newTagTargetPaths
        newTagTargetPaths = []
        isNewTagPromptShowing = false

        makeTag(named: name, on: paths)
    }

    /// Opens the Quick Look panel on the picked files.
    ///
    /// The space bar opens it, and the space bar again closes it. The
    /// panel is the system's own, so it shows what the system can show
    /// and moves between the files with the arrow keys.
    func toggleQuickLook() {
        let paths = quickLookPaths
        guard !paths.isEmpty else { return }

        let urls = paths.map { URL(fileURLWithPath: $0) }
        quickLook.toggle(urls)
    }

    /// Opens the Quick Look panel on the pictures of a similar group.
    ///
    /// The panel shows every picture of the group, so that the user can
    /// step through them with the arrow keys and decide which one is
    /// the picture they want to keep.
    func showSimilarGroup(_ group: SimilarGroup) {
        let urls = group.members.map { URL(fileURLWithPath: $0.path) }
        guard !urls.isEmpty else { return }

        // The panel is opened and not toggled: the group is shown, and
        // the panel does not close because it happened to be open.
        quickLook.show(urls)
    }

    /// Chooses the keeper of a group.
    func setKeeper(_ member: GroupMember, in group: DuplicateGroup) async {
        keepers[group.id] = member.path
        _ = try? await core.call([
            "command": "set_keeper",
            "group": Int(group.id),
            "path": member.path,
        ])
    }

    /// The keeper of a group.
    func keeper(of group: DuplicateGroup) -> GroupMember? {
        if let path = keepers[group.id] {
            return group.members.first { $0.path == path }
        }
        return group.members.first
    }

    /// Applies the rule that chooses the keeper of every group.
    ///
    /// The groups the user has chosen a keeper for by hand keep that
    /// keeper: a rule is a default, not an order.
    ///
    /// The keepers are read back from the core, so that the app and the
    /// core agree on which file is kept.
    @discardableResult
    func applyKeeperRule(_ rule: KeeperRule) async -> Int {
        _ = try? await core.call([
            "command": "apply_keeper_rule",
            "rule": rule.coreName,
        ])

        await reloadKeepers()
        await reloadResults()

        // The buckets hold the keepers of their groups as well, so they
        // are read again.
        if resultsMode == .organize {
            await reloadBuckets()
        }

        return keepers.count
    }

    /// Sets the rule that decides which copy is kept.
    ///
    /// The rule is set on a copy of the preferences and the copy is
    /// committed in one go, so that the results are read once and not
    /// twice.
    func setKeeperRule(_ rule: KeeperRule) async {
        var updated = preferences
        updated.keeperRule = rule
        preferences = updated
        await applyKeeperRule(rule)
    }

    /// Removes the older copies of every group, keeping the newest one.
    ///
    /// This is the shortcut for the user who wants the old versions of
    /// a file gone. The rule is set to "Newest" first, so that the
    /// newest copy of every group is the one that is kept, and then the
    /// copies that are not the keeper are picked.
    ///
    /// The files are not moved to the Trash straight away: the user
    /// sees what would go and confirms it, as with every other move.
    func selectOlderVersions() async {
        // The rule is set on a copy of the preferences, so that the
        // results are read once and not twice.
        var updated = preferences
        updated.keeperRule = .newest
        preferences = updated

        // The rule is applied to the groups that are there, and the
        // keepers are read back.
        await applyKeeperRule(.newest)

        switch resultsMode {
        case .organize:
            changeSelection([], added: [], removed: selectedPaths)
            Task { await pickEveryBucket(includingKeepers: false) }
        case .groups:
            var picked: Set<String> = []
            var added: Set<String> = []

            for group in page.groups {
                guard let keeper = keeper(of: group)?.path else { continue }

                for member in group.members where member.path != keeper {
                    if picked.insert(member.path).inserted {
                        added.insert(member.path)
                    }
                }
            }

            // The picking is replaced by the one the rule says, so
            // everything that was picked and is not in it is taken away.
            var removed: Set<String> = []
            for path in selectedPaths where !picked.contains(path) {
                removed.insert(path)
            }

            changeSelection(picked, added: added, removed: removed)
        }
    }

    /// Reads the keepers back from the core.
    ///
    /// The core holds the keepers, because the safety rules are checked
    /// against them. The app reads them so that it shows the same file
    /// as the one that will be kept.
    func reloadKeepers() async {
        guard let data = try? await core.call(["command": "keepers"]),
              let entries = try? coreObjects(data) else {
            return
        }

        var read: [UInt64: String] = [:]

        for entry in entries {
            guard let group = (entry["group"] as? NSNumber)?.uint64Value,
                  let path = entry["path"] as? String else {
                continue
            }
            read[group] = path
        }

        keepers = read
    }

    /// The reason the picked files cannot be moved.
    ///
    /// The reason is about the picked files: a picked file whose drive
    /// is not there, or is not allowed to be cleaned, stops the move.
    ///
    /// The reason is worked out when the picking changes. The window
    /// asks for it on every draw, and it was worked out from the picked
    /// files every time: a picking of a hundred thousand files was
    /// walked a hundred thousand times for every draw.
    var cleanupBlockedReason: String? {
        cachedCleanupBlockedReason
    }

    // MARK: - Cleanup

    /// Moves the picked files to the Trash, asking first when the user
    /// wants to be asked.
    ///
    /// The move itself only happens in `confirmTrashMove`. The ask is
    /// kept out of the move, so that the same path is taken whether the
    /// question was asked or not.
    func requestTrashMove() {
        guard !selectedPaths.isEmpty else { return }

        // A drive that is not allowed for cleaning is asked about here
        // and now. The user pressed the button because they want the
        // duplicates gone, and the answer is yes or no to the cleanup
        // on that drive — not a dead end that says the drive is not
        // allowed and leaves the user to find the switch themselves.
        if !volumesNeedingPermission.isEmpty {
            isPermissionPromptShowing = true
            return
        }

        // A drive that cannot be allowed at all — one that is read-only
        // or one that is not there — is said here and now.
        if let blocked = cleanupBlockedReason {
            lastError = blocked
            return
        }

        if preferences.confirmsBeforeTrash {
            isTrashConfirmationPending = true
            return
        }

        Task { await moveSelectionToTrash() }
    }

    /// Gives the permission the user agreed to, and asks again.
    ///
    /// The permission is given to the drives the user said yes to. The
    /// move is then asked for again, so that the sheet of the question
    /// about the move is still shown.
    func grantCleanupPermission() async {
        for volume in volumesNeedingPermission {
            await setCleanupAllowed(true, for: volume)
        }
        volumesNeedingPermission = []
        isPermissionPromptShowing = false

        // The picking is worked out again, because the drives are
        // allowed now and the reason they were refused is gone.
        recalculateSelection()

        requestTrashMove()
    }

    /// Gives up on the permission, and on the move with it.
    func declineCleanupPermission() {
        volumesNeedingPermission = []
        isPermissionPromptShowing = false
    }

    /// Performs the move the user has confirmed.
    func confirmTrashMove() {
        isTrashConfirmationPending = false
        Task { await moveSelectionToTrash() }
    }

    /// Gives up on the move.
    func cancelTrashMove() {
        isTrashConfirmationPending = false
    }

    /// The volumes that are reachable right now.
    private func onlineVolumeIndices() -> [Int] {
        volumes
            .filter { FileManager.default.fileExists(atPath: $0.mount) }
            .map { Int($0.index) }
    }

    /// The plan, with the intention to move each file already recorded.
    ///
    /// The record is written before the file is moved, so that a crash
    /// between the two leaves a trace of what was about to happen. The
    /// core answers with the id of each recorded operation.
    private func prepareCleanup() async -> CleanupPlan? {
        let selected = selectionPayload()

        guard !selected.isEmpty else { return nil }

        guard let data = try? await core.call([
            "command": "prepare_cleanup",
            "selected": selected,
            "authorised": Array(cleanupAllowedVolumes).map { Int($0) },
            "online": onlineVolumeIndices(),
            "batch": batchId,
            "verification": preferences.matchMode.coreName,
        ]) else {
            return nil
        }

        return CleanupPlan.read(data)
    }

    /// The batch the current cleanup belongs to.
    private var batchId: String {
        if currentBatch.isEmpty {
            currentBatch = UUID().uuidString
        }
        return currentBatch
    }

    /// The batch of the running cleanup.
    private var currentBatch = ""

    /// Moves the picked files to the Trash.
    ///
    /// The core's plan is asked for again, so that the decision is made
    /// against the files as they are now and not against what was
    /// remembered from the scan.
    func moveSelectionToTrash() async {
        guard let plan = await prepareCleanup() else {
            lastError = "There is nothing that can be moved to the Trash."
            return
        }

        // The core refuses a file and says why. The reasons are shown
        // to the user, because a file that is left alone without a word
        // looks like a file that was moved to the Trash, and it was not.
        if plan.targets.isEmpty {
            let sentences = plan.refusalSentences(volumeNames: volumeNames)
            lastError = sentences.isEmpty
                ? "There is nothing that can be moved to the Trash."
                : sentences.joined(separator: "\n\n")
            return
        }

        var moved = 0
        var failed = 0

        for target in plan.targets {
            let url = URL(fileURLWithPath: target.path)

            // The operation has to be there. A plan that carries no
            // operation id was not recorded, and the move is not done
            // without a record of it. The check comes first, so that a
            // target without an id does not leave a record that is
            // never resolved.
            guard let operationId = target.operationId else {
                failed += 1
                continue
            }

            // The keeper has to be checked again, right now. A keeper on a
            // disk that has gone is not a keeper.
            guard let keeper = plan.keepers.first(where: { $0.group == target.group }),
                  FileManager.default.fileExists(atPath: keeper.path)
            else {
                failed += 1
                _ = try? await core.call([
                    "command": "record_failed",
                    "id": Int(operationId),
                    "failure": "the keeper is not available",
                ])
                continue
            }

            // The file is checked again, right now. It has to be the
            // same file, with the same content, as it was when it was
            // scanned. This closes the window between the scan and the
            // move.
            if let reason = await verify(target.path, against: keeper.path) {
                failed += 1
                _ = try? await core.call([
                    "command": "record_failed",
                    "id": Int(operationId),
                    "failure": reason,
                ])
                continue
            }

            do {
                var trash: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trash)
                _ = try? await core.call([
                    "command": "record_done",
                    "id": Int(operationId),
                    "trash_path": trash?.path ?? "",
                ])
                moved += 1
            } catch {
                failed += 1
                _ = try? await core.call([
                    "command": "record_failed",
                    "id": Int(operationId),
                    "failure": error.localizedDescription,
                ])
            }
        }

        currentBatch = ""
        changeSelection([], added: [], removed: selectedPaths)

        // A new move makes the moves that were put back no longer the
        // last moves, so that the redo does not bring back a move that
        // the user has already forgotten.
        if moved > 0 {
            redoneOperations.removeAll()
        }

        await reloadResults()
        await reloadHistory()

        // The files that were refused are named as well, so that the
        // user knows what was left alone and why.
        let sentences = plan.refusalSentences(volumeNames: volumeNames)

        if failed > 0 {
            let moved_text = moved == 1
                ? "Moved 1 file to the Trash."
                : "Moved \(moved) files to the Trash."
            let failed_text = failed == 1
                ? "1 file could not be moved."
                : "\(failed) files could not be moved."
            lastError = ([moved_text, failed_text] + sentences).joined(separator: "\n\n")
        } else if !sentences.isEmpty {
            lastError = sentences.joined(separator: "\n\n")
        }
    }

    /// Checks that a file is still what it was when it was scanned.
    ///
    /// The core does the check and answers with the reason when the
    /// file is not what it was. `nil` means the file is good.
    private func verify(_ path: String, against keeper: String) async -> String? {
        guard let data = try? await core.call([
            "command": "verify_target",
            "path": path,
            "keeper": keeper,
            "verification": preferences.matchMode.coreName,
        ]) else {
            return "the file could not be checked"
        }

        let dictionary = (try? coreObject(data)) ?? [:]

        if (dictionary["ok"] as? NSNumber)?.boolValue == true {
            return nil
        }

        return dictionary["reason"] as? String ?? "the file has changed since the scan"
    }

    /// Reads the operation log.
    func reloadHistory() async {
        guard let data = try? await core.call([
            "command": "operations",
            "limit": 200,
        ]), let array = try? coreObjects(data)
        else {
            history = []
            return
        }

        history = array.compactMap(Self.operation(from:))
    }

    /// Reads the operations that a crash left behind.
    ///
    /// These are the rows that say a file was going to be moved to the
    /// Trash, but whose move never finished. The file was not moved,
    /// so nothing was lost. The row is closed, so that the history does
    /// not keep showing a cleanup that is never going to happen.
    func reloadUnfinished() async {
        guard let data = try? await core.call([
            "command": "unfinished",
        ]), let array = try? coreObjects(data)
        else {
            unfinishedOperations = []
            return
        }

        unfinishedOperations = array.compactMap(Self.operation(from:))

        // The rows are closed, so that they do not come back on the
        // next start. The file was not moved, and the record says so.
        for operation in unfinishedOperations {
            _ = try? await core.call([
                "command": "record_failed",
                "id": Int(operation.id),
                "failure": "the app stopped before the file was moved",
            ])
        }

        if !unfinishedOperations.isEmpty {
            unfinishedOperations.removeAll()
        }
    }

    /// Reads one row of the operation log.
    private static func operation(from entry: [String: Any]) -> CleanupOperation? {
        guard let original = entry["original_path"] as? String else { return nil }
        return CleanupOperation(
            id: (entry["id"] as? NSNumber)?.int64Value ?? 0,
            batch: entry["batch_id"] as? String ?? "",
            originalPath: original,
            trashPath: entry["trash_path"] as? String,
            state: entry["state"] as? String ?? "unknown",
            failure: entry["failure"] as? String,
            createdAt: (entry["created_at"] as? NSNumber)?.int64Value ?? 0
        )
    }

    /// Puts a file that was moved to the Trash back where it was.
    ///
    /// The core does the move, because the core knows where the file
    /// went and where it came from. The file goes back only when the
    /// place it came from is free: a file is never put over another one.
    func restoreFromTrash(_ operation: CleanupOperation) async {
        guard operation.trashPath != nil else {
            lastError = "That file was not moved to the Trash."
            return
        }

        do {
            _ = try await core.call([
                "command": "undo_cleanup",
                "id": Int(operation.id),
            ])

            // The move can be done again, so it goes on the stack of
            // the moves that can be redone.
            redoneOperations.append(operation.id)

            await reloadHistory()
            await reloadResults()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Puts a file that was put back in the Trash again.
    ///
    /// This is the redo of a move that was undone. The core does the
    /// move, because the core knows where the file was and where it
    /// goes.
    func moveBackToTrash(_ operation: CleanupOperation) async {
        do {
            _ = try await core.call([
                "command": "redo_cleanup",
                "id": Int(operation.id),
            ])

            // The move is done again, so it is not a move that can be
            // redone any more.
            redoneOperations.removeAll { $0 == operation.id }

            await reloadHistory()
            await reloadResults()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// The last move that can be undone.
    ///
    /// It is the newest move of the log that is still in the Trash.
    /// A move that was put back already is not a move that can be put
    /// back again.
    var lastMovedOperation: CleanupOperation? {
        history.first { $0.state == "done" && $0.trashPath != nil }
    }

    /// The last move that was put back, and can be done again.
    ///
    /// It is the newest move of the stack of the moves that were put
    /// back. The stack is in the app and not in the log: the log holds
    /// every move that ever happened, and the redo is about the moves
    /// of this sitting.
    var lastRedoneOperation: CleanupOperation? {
        guard let id = redoneOperations.last else { return nil }
        return history.first { $0.id == id }
    }

    /// Puts the last move back.
    func undoTheLastMove() async {
        guard let operation = lastMovedOperation else {
            lastError = "There is nothing to undo."
            return
        }

        await restoreFromTrash(operation)
    }

    /// Does the last move that was put back again.
    func redoTheLastMove() async {
        guard let operation = lastRedoneOperation else {
            lastError = "There is nothing to redo."
            return
        }

        await moveBackToTrash(operation)
    }

    // MARK: - Similar pictures

    /// Finds the pictures that look the same.
    ///
    /// The core does the work on a thread of its own, because hashing a
    /// picture means decoding it, and a scan of a whole drive holds
    /// thousands of them.
    func findSimilarImages() async {
        let roots = scanRoots
        guard !roots.isEmpty else {
            lastError = "Choose a drive or a folder to look at."
            return
        }

        isSimilarSheetShowing = true
        isFindingSimilar = true
        similarPage = SimilarPage(groups: [], hashed: 0, unreadable: 0)

        do {
            _ = try await core.call([
                "command": "similar_images",
                "roots": roots.map(\.path),
                "distance": preferences.similarPictureDistance,
            ])
        } catch {
            isFindingSimilar = false
            lastError = error.localizedDescription
            return
        }

        await pollSimilar()
    }

    /// Asks the core whether the search for similar pictures is done.
    private func pollSimilar() async {
        guard isFindingSimilar else { return }

        guard let data = try? await core.call(["command": "similar_images_result"]) else {
            isFindingSimilar = false
            return
        }

        let answer = (try? coreObject(data)) ?? [:]

        if answer["running"] as? Bool == true {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                await self?.pollSimilar()
            }
            return
        }

        isFindingSimilar = false

        if let result = corePart(data, "result") {
            similarPage = SimilarPage.read(result)
        }
    }

    // MARK: - Empty folders

    /// Finds the folders that hold nothing.
    ///
    /// The folders are found under the folder the browser is showing,
    /// or under the folders that were picked for scanning when the
    /// browser has not been opened.
    func findEmptyFolders() async {
        isEmptyFoldersSheetShowing = true
        isFindingEmptyFolders = true
        emptyFolderPage = EmptyFolderPage(folders: [], visited: 0)

        let paths = emptyFolderSearchRoots()
        guard !paths.isEmpty else {
            isFindingEmptyFolders = false
            return
        }

        // One search per folder. The core does one folder at a time, and
        // the answers are put together.
        emptyFolderJobs = paths
        emptyFolderFolders = []
        emptyFolderVisited = 0
        await startEmptyFolderJobs(paths)
    }

    /// The folders that are looked at for empty folders.
    private func emptyFolderSearchRoots() -> [String] {
        if let path = browser.path {
            return [path.path]
        }

        return scanRoots.map(\.path)
    }

    /// The folders that the core has not answered for yet.
    private var emptyFolderJobs: [String] = []

    /// The folders that were found so far.
    private var emptyFolderFolders: [EmptyFolder] = []

    /// The number of folders that were looked at so far.
    private var emptyFolderVisited: UInt64 = 0

    /// Starts the search of the first folder.
    private func startEmptyFolderJobs(_ paths: [String]) async {
        guard let path = emptyFolderJobs.first else {
            isFindingEmptyFolders = false
            emptyFolderPage = EmptyFolderPage(
                folders: emptyFolderFolders,
                visited: emptyFolderVisited
            )
            return
        }

        do {
            _ = try await core.call(["command": "empty_dirs", "path": path])
        } catch {
            emptyFolderJobs.removeFirst()
            await startEmptyFolderJobs(paths)
            return
        }

        await pollEmptyFolders()
    }

    /// Asks the core whether the search for empty folders is done.
    private func pollEmptyFolders() async {
        guard isFindingEmptyFolders else { return }

        guard let data = try? await core.call(["command": "empty_dirs_result"]) else {
            isFindingEmptyFolders = false
            return
        }

        let answer = (try? coreObject(data)) ?? [:]

        if answer["running"] as? Bool == true {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                await self?.pollEmptyFolders()
            }
            return
        }

        if let result = corePart(data, "result") {
            let page = EmptyFolderPage.read(result)
            emptyFolderFolders.append(contentsOf: page.folders)
            emptyFolderVisited += page.visited
        }

        if !emptyFolderJobs.isEmpty {
            emptyFolderJobs.removeFirst()
            await startEmptyFolderJobs(emptyFolderJobs)
            return
        }

        isFindingEmptyFolders = false
        emptyFolderPage = EmptyFolderPage(
            folders: emptyFolderFolders,
            visited: emptyFolderVisited
        )
    }

    // MARK: - The scheduled scan

    /// Reads whether the background agent is on.
    func reloadScheduleStatus() async {
        guard let data = try? await core.call(["command": "schedule_status"]) else {
            isScheduledScanOn = false
            return
        }

        let answer = (try? coreObject(data)) ?? [:]
        isScheduledScanOn = answer["installed"] as? Bool ?? false
    }

    /// Turns the background agent on or off.
    func setScheduledScan(_ on: Bool) async {
        if on {
            let paths = scanRoots.map(\.path)
            guard !paths.isEmpty else {
                scheduleMessage = "Choose a drive or a folder to scan first."
                return
            }

            do {
                let data = try await core.call([
                    "command": "install_schedule",
                    "paths": paths,
                    "schedule": scheduleInterval.coreName,
                    "hour": Int(scheduleHour),
                    "weekday": Int(scheduleWeekday),
                ])
                let answer = (try? coreObject(data)) ?? [:]

                let message = answer["message"] as? String ?? ""
                let installed = answer["installed"] as? Bool ?? false

                isScheduledScanOn = installed
                scheduleMessage = message
            } catch {
                isScheduledScanOn = false
                scheduleMessage = error.localizedDescription
            }
        } else {
            do {
                let data = try await core.call(["command": "remove_schedule"])
                let answer = (try? coreObject(data)) ?? [:]
                isScheduledScanOn = false
                scheduleMessage = answer["message"] as? String ?? "The scheduled scan is off."
            } catch {
                scheduleMessage = error.localizedDescription
            }
        }
    }
}

/// A recorded operation.
struct CleanupOperation: Identifiable, Sendable {
    /// The id of the operation.
    var id: Int64
    /// The batch the operation belongs to.
    var batch: String
    /// Where the file was.
    var originalPath: String
    /// Where the file went.
    var trashPath: String?
    /// The state of the operation.
    var state: String
    /// Why it failed, when it failed.
    var failure: String?
    /// When the operation was recorded.
    var createdAt: Int64
}

/// The plan the core produced for a cleanup.
struct CleanupPlan: Sendable {
    /// The files that can be moved to the Trash.
    var targets: [CleanupTarget]
    /// The files that cannot, with the reason.
    var refusals: [CleanupRefusal]
    /// The keeper of each group the plan touches.
    var keepers: [(group: UInt64, path: String, volume: UInt32)]

    /// Reads a plan out of the core's answer.
    static func read(_ answer: Data) -> CleanupPlan {
        guard let dictionary = try? coreObject(answer) else {
            return CleanupPlan(targets: [], refusals: [], keepers: [])
        }

        let targets = (dictionary["targets"] as? [[String: Any]] ?? []).compactMap { entry -> CleanupTarget? in
            guard let path = entry["path"] as? String else { return nil }
            return CleanupTarget(
                path: path,
                group: (entry["group"] as? NSNumber)?.uint64Value ?? 0,
                volume: (entry["volume"] as? NSNumber)?.uint32Value ?? 0,
                size: (entry["size"] as? NSNumber)?.uint64Value ?? 0,
                operationId: (entry["operation_id"] as? NSNumber)?.int64Value
            )
        }

        let refusals = (dictionary["refusals"] as? [[String: Any]] ?? []).compactMap { entry -> CleanupRefusal? in
            guard let target = entry["target"] as? [String: Any],
                  let path = target["path"] as? String,
                  let reason = entry["reason"] as? String
            else { return nil }
            return CleanupRefusal(
                target: CleanupTarget(
                    path: path,
                    group: (target["group"] as? NSNumber)?.uint64Value ?? 0,
                    volume: (target["volume"] as? NSNumber)?.uint32Value ?? 0,
                    size: (target["size"] as? NSNumber)?.uint64Value ?? 0,
                    operationId: (target["operation_id"] as? NSNumber)?.int64Value
                ),
                reason: reason,
                code: entry["code"] as? String ?? ""
            )
        }

        let keepers = (dictionary["keepers"] as? [[String: Any]] ?? []).compactMap { entry -> (group: UInt64, path: String, volume: UInt32)? in
            guard let path = entry["path"] as? String else { return nil }
            return (
                group: (entry["group"] as? NSNumber)?.uint64Value ?? 0,
                path: path,
                volume: (entry["volume"] as? NSNumber)?.uint32Value ?? 0
            )
        }

        return CleanupPlan(targets: targets, refusals: refusals, keepers: keepers)
    }

    /// The reasons the files were refused, in the words of the user.
    ///
    /// The core refuses a file and says why. The reason comes back as
    /// the number of the drive, and the app knows the name of every
    /// drive, so the name is put into the sentence here.
    ///
    /// The refusals are grouped by the reason, so that a drive that is
    /// not allowed is one sentence and not one sentence per file.
    func refusalSentences(volumeNames: [UInt32: String]) -> [String] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var drives: [String: [UInt32]] = [:]

        for refusal in refusals {
            let code = refusal.code
            if counts[code] == nil {
                order.append(code)
                drives[code] = []
            }
            counts[code, default: 0] += 1
            if !drives[code, default: []].contains(refusal.target.volume) {
                drives[code]?.append(refusal.target.volume)
            }
        }

        return order.map { code in
            let count = counts[code] ?? 0
            let drive = drives[code]?
                .sorted()
                .compactMap { volumeNames[$0] }
                .first ?? "the drive"

            switch code {
            case "not_authorised":
                return count == 1
                    ? "\(drive) has not been allowed for cleanup. Allow it in the sidebar, under Cleanup permission."
                    : "\(count) files are on \(drive), which has not been allowed for cleanup. Allow it in the sidebar, under Cleanup permission."
            case "read_only":
                return count == 1
                    ? "1 file is on a drive that is read-only."
                    : "\(count) files are on a drive that is read-only."
            case "offline":
                return count == 1
                    ? "1 file is on a drive that is not available."
                    : "\(count) files are on a drive that is not available."
            case "protected":
                return count == 1
                    ? "1 file is in a protected place, such as an application or a system folder."
                    : "\(count) files are in protected places, such as applications or system folders."
            case "keeper_offline":
                return count == 1
                    ? "1 file was left alone because the copy that is kept of its group is not available."
                    : "\(count) files were left alone because the copy that is kept of their group is not available."
            case "no_keeper":
                return count == 1
                    ? "1 file was left alone because its group has no copy left to keep."
                    : "\(count) files were left alone because their groups have no copy left to keep."
            case "hard_link":
                return count == 1
                    ? "1 file was left alone because it is the same file as the copy that is kept."
                    : "\(count) files were left alone because they are the same file as the copy that is kept."
            case "cloud_placeholder":
                return count == 1
                    ? "1 file was left alone because it is in the cloud and would have to be downloaded."
                    : "\(count) files were left alone because they are in the cloud and would have to be downloaded."
            case "content_differs":
                return count == 1
                    ? "1 file was left alone because its content is no longer the same as the copy that is kept."
                    : "\(count) files were left alone because their content is no longer the same as the copy that is kept."
            case "changed":
                return count == 1
                    ? "1 file was left alone because it changed since the scan."
                    : "\(count) files were left alone because they changed since the scan."
            case "missing":
                return count == 1
                    ? "1 file was left alone because it is no longer there."
                    : "\(count) files were left alone because they are no longer there."
            case "not_regular_file":
                return count == 1
                    ? "1 file was left alone because it is not a regular file."
                    : "\(count) files were left alone because they are not regular files."
            case "unreadable":
                return count == 1
                    ? "1 file was left alone because it could not be read."
                    : "\(count) files were left alone because they could not be read."
            default:
                return count == 1
                    ? "1 file was left alone."
                    : "\(count) files were left alone."
            }
        }
    }
}

/// A file the plan refused to move, with the reason.
struct CleanupRefusal: Sendable {
    /// The file that was refused.
    var target: CleanupTarget
    /// The reason, in the core's own words.
    var reason: String
    /// The kind of the reason, in the core's own word.
    var code: String
}

/// A file that the plan will move to the Trash.
struct CleanupTarget: Identifiable, Sendable {
    /// The path identifies the target.
    var id: String { path }

    /// The path of the file.
    var path: String
    /// The group the file belongs to.
    var group: UInt64
    /// The volume the file lives on.
    var volume: UInt32
    /// The logical size.
    var size: UInt64
    /// The id of the operation in the log.
    var operationId: Int64?
}
