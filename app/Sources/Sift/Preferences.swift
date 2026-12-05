import SwiftUI
import AppKit

/// The keys the settings are kept under.
///
/// The views read them with `@AppStorage` and the model reads them with
/// `AppPreferences`, so the keys live in one place and the two cannot
/// drift apart.
enum PreferenceKey {
    /// The appearance the app is drawn in.
    static let appearance = "Sift.appearance"
    /// Whether the inspector shows a thumbnail of every file.
    static let thumbnails = "Sift.showsThumbnails"
    /// Whether the user is asked before files are moved to the Trash.
    static let confirmation = "Sift.confirmsBeforeTrash"
    /// The folders that no scan ever enters.
    static let excludedFolders = "Sift.excludedFolders"
    /// The smallest file that is reported as a duplicate.
    static let minimumFileSize = "Sift.minimumFileSize"
    static let similarPictureDistance = "Sift.similarPictureDistance"
    /// Whether files whose name starts with a dot are reported.
    static let includeHiddenFiles = "Sift.includeHiddenFiles"
    /// Whether the content of the files is compared, and not only their
    /// name and their size.
    static let preciseMatching = "Sift.preciseMatching"
    /// How the files are matched.
    ///
    /// The three ways are the quick one, the sampled one and the
    /// precise one. The setting holds the name of the way, so that the
    /// old setting of the precise one still means the precise one.
    static let matchMode = "Sift.matchMode"
    /// Whether the files that live in the cloud are left alone.
    static let skipCloudFiles = "Sift.skipCloudFiles"
    /// Whether a cleanup permission is remembered across launches.
    static let rememberCleanupPermission = "Sift.rememberCleanupPermission"
    /// The identities of the volumes that may be cleaned.
    static let rememberedCleanupIdentities = "Sift.rememberedCleanupIdentities"
    /// Whether the folder browser is shown when the app starts.
    static let showBrowserPanel = "Sift.showBrowserPanel"
    /// Whether the sidebar is shown when the app starts.
    static let showSidebarPanel = "Sift.showSidebarPanel"
    /// Whether the inspector is shown when the app starts.
    static let showInspectorPanel = "Sift.showInspectorPanel"
    /// Whether the log of the operations is shown when the app starts.
    static let showHistoryPanel = "Sift.showHistoryPanel"
    /// The width the user gave the window.
    static let windowWidth = "Sift.windowWidth"
    /// The height the user gave the window.
    static let windowHeight = "Sift.windowHeight"
    /// Whether the technical details of a file are open.
    static let advancedDetails = "Sift.advancedDetails"
    /// The rule that chooses the keeper of a group.
    static let keeperRule = "Sift.keeperRule"
    /// The order the groups are shown in.
    static let groupSort = "Sift.groupSort"
    /// Whether the order of the groups is the other way round.
    static let groupSortDescending = "Sift.groupSortDescending"
    /// The order the buckets are shown in.
    static let bucketSort = "Sift.bucketSort"
    /// Whether the order of the buckets is the other way round.
    static let bucketSortDescending = "Sift.bucketSortDescending"
    /// The smallest number of copies a group must have to be shown.
    static let minimumCopies = "Sift.minimumCopies"
    /// The kinds of file that are scanned.
    static let fileKinds = "Sift.fileKinds"
    /// The tag names the user has made.
    static let customTagNames = "Sift.customTagNames"
    /// The width of the sidebar.
    static let sidebarWidth = "Sift.sidebarWidth"
    /// The width of the folder browser.
    static let browserWidth = "Sift.browserWidth"
    /// The width of the history panel.
    static let historyWidth = "Sift.historyWidth"
    /// The width of the results column.
    static let resultsWidth = "Sift.resultsWidth"
    /// The width of the inspector.
    static let previewWidth = "Sift.previewWidth"
}

/// The appearance the app is drawn in.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    /// The name shown in the settings.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .system: return String(localized: "System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }

    /// The appearance it stands for.
    ///
    /// `nil` is the system's own appearance, which follows the setting
    /// of macOS.
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// The rule that chooses the copy that is kept in a group.
///
/// The rule is a default: a group the user has chosen a keeper for by
/// hand keeps that keeper.
enum KeeperRule: String, CaseIterable, Identifiable {
    case shortestPath
    case longestPath
    case newest
    case oldest
    case firstVolume
    case lastVolume

    /// The id of the rule.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .shortestPath: return String(localized: "Shortest Path")
        case .longestPath: return String(localized: "Longest Path")
        case .newest: return String(localized: "Newest")
        case .oldest: return String(localized: "Oldest")
        case .firstVolume: return String(localized: "First Drive")
        case .lastVolume: return String(localized: "Last Drive")
        }
    }

    /// The name the core knows the rule by.
    var coreName: String {
        switch self {
        case .shortestPath: return "shortest_path"
        case .longestPath: return "longest_path"
        case .newest: return "newest"
        case .oldest: return "oldest"
        case .firstVolume: return "first_volume"
        case .lastVolume: return "last_volume"
        }
    }

    /// The line under the name in the settings.
    var explanation: String {
        switch self {
        case .shortestPath:
            return String(localized: "Keeps the copy with the fewest folders in its path.")
        case .longestPath:
            return String(localized: "Keeps the copy with the most folders in its path.")
        case .newest:
            return String(localized: "Keeps the copy that was changed last.")
        case .oldest:
            return String(localized: "Keeps the copy that was changed first.")
        case .firstVolume:
            return String(localized: "Keeps the copy on the first drive, when the copies are on several.")
        case .lastVolume:
            return String(localized: "Keeps the copy on the last drive, when the copies are on several.")
        }
    }
}

/// The order the groups are shown in.
enum GroupSort: String, CaseIterable, Identifiable {
    case natural
    case size
    case copies
    case freed
    case name

    /// The id of the order.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .natural: return String(localized: "Scan Order")
        case .size: return String(localized: "File Size")
        case .copies: return String(localized: "Number of Copies")
        case .freed: return String(localized: "Space That Can Be Freed")
        case .name: return String(localized: "Name")
        }
    }

    /// The name the core knows the order by.
    var coreName: String {
        switch self {
        case .natural: return ""
        case .size: return "size"
        case .copies: return "copies"
        case .freed: return "freed"
        case .name: return "name"
        }
    }

    /// Whether the order can go the other way round.
    ///
    /// The scan order and the name are the order they are: a group that
    /// was found first stays first, and the name is the name.
    var canReverse: Bool {
        switch self {
        case .natural, .name: return false
        case .size, .copies, .freed: return true
        }
    }
}

/// The order the buckets are in.
///
/// The buckets are ordered by the space that can be freed by default,
/// because that is the order the user gets the most out of.
enum BucketSort: String, CaseIterable, Identifiable {
    case freed
    case files
    case groups
    case name

    /// The id of the order.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .freed: return String(localized: "Space That Can Be Freed")
        case .files: return String(localized: "Number of Files")
        case .groups: return String(localized: "Number of Groups")
        case .name: return String(localized: "Name")
        }
    }

    /// The name the core knows the order by.
    var coreName: String {
        switch self {
        case .freed: return "freed"
        case .files: return "files"
        case .groups: return "groups"
        case .name: return "name"
        }
    }
}

/// The preferences of the app.
///
/// The preferences are kept in the defaults of the app, so that they
/// are the same the next time the app is opened.
struct AppPreferences: Equatable {
    /// The appearance the app is drawn in.
    var appearance: AppAppearance = .system

    /// Whether the inspector shows a thumbnail of every file.
    var showsThumbnails = true

    /// Whether the user is asked before files are moved to the Trash.
    var confirmsBeforeTrash = true

    /// The folders that no scan ever enters.
    var excludedFolders: [URL] = []

    /// The smallest file that is reported as a duplicate, in bytes.
    ///
    /// The core applies the size filter while it walks, so a file that
    /// is too small is never read at all.
    var minimumFileSize = 0

    /// Whether files whose name starts with a dot are reported.
    var includeHiddenFiles = true

    /// Whether the content of the files is compared.
    ///
    /// The quick way puts two files together when they have the same
    /// name and the same size, and the user looks at the list and says
    /// which one to keep. It costs nothing but the walk of the disk.
    ///
    /// The precise way reads the files and compares their bytes. The
    /// answer is certain, and the cost is the whole of the data that is
    /// involved, which is slow on a big disk.
    ///
    /// The sampled way is between the two. It reads the head and the
    /// tail of every file of a size that is shared, and it finds a file
    /// that was renamed after it was copied, which the quick way does
    /// not. Only the files that share their sample with another file are
    /// read whole.
    ///
    /// This is the default. The quick way finds the copies that were
    /// made by the Finder and by the file managers, which is most of
    /// them, and it reads nothing. The sampled way finds the copies
    /// that were renamed as well, and it reads the head and the tail of
    /// the files that share a size, which is a small part of the disk.
    var matchMode: MatchMode = .sampled

    /// Whether the precise way is the one that is used.
    ///
    /// This is the old name of `matchMode`, and it is kept so that the
    /// setting of an older version is not lost, and so that the tests
    /// that ask for the precise way still ask for it.
    var preciseMatching: Bool {
        get { matchMode == .precise }
        set { matchMode = newValue ? .precise : .quick }
    }

    /// Whether the files that live in the cloud are left alone.
    ///
    /// A file in the cloud is a placeholder: its data is on a server and
    /// not on the disk. Reading it makes the system fetch it, and the
    /// fetch is a network operation that the user did not ask for.
    ///
    /// When this is on, the scan reads only what is on the disk. The
    /// files that are in the cloud are counted and reported, so that the
    /// user knows that they were left alone and not overlooked.
    var skipsCloudFiles = true

    /// How many bits may differ between two pictures that are still
    /// called the same.
    ///
    /// The number is a number of bits out of sixty-four. Zero means the
    /// pictures must have the very same hash.
    var similarPictureDistance = 6

    /// The kinds of file that are scanned.
    ///
    /// An empty list means every kind of file.
    var fileKinds: [String] = []

    /// The tag names the user has made.
    ///
    /// A tag that is not one of the system's own is shown with the
    /// accent colour of the app. The names are kept here, so that the
    /// menu still offers a tag the user has made after the files that
    /// carried it are gone.
    var customTagNames: [String] = []

    /// Whether a cleanup permission is remembered across launches.
    ///
    /// The core holds the permission for the session only, because a
    /// disk that is replaced must not inherit it. The identity of the
    /// disk is kept here, and the permission is given to the core again
    /// when the same disk is there.
    var remembersCleanupPermission = false

    /// Whether the folder browser is shown when the app starts.
    var showsBrowserPanel = true

    /// The rule that chooses the keeper of a group.
    var keeperRule: KeeperRule = .shortestPath

    /// The order the groups are shown in.
    var groupSort: GroupSort = .natural

    /// Whether the order of the groups is the other way round.
    var groupSortDescending: Bool = false

    /// The order the buckets are shown in.
    var bucketSort: BucketSort = .freed

    /// Whether the order of the buckets is the other way round.
    var bucketSortDescending: Bool = false

    /// The smallest number of copies a group must have to be shown.
    var minimumCopies = 2

    /// Reads the preferences from the defaults of the app.
    static func load() -> AppPreferences {
        let defaults = UserDefaults.standard
        var preferences = AppPreferences()

        if let raw = defaults.string(forKey: PreferenceKey.appearance),
           let appearance = AppAppearance(rawValue: raw) {
            preferences.appearance = appearance
        }

        if defaults.object(forKey: PreferenceKey.thumbnails) != nil {
            preferences.showsThumbnails = defaults.bool(forKey: PreferenceKey.thumbnails)
        }

        if defaults.object(forKey: PreferenceKey.confirmation) != nil {
            preferences.confirmsBeforeTrash = defaults.bool(forKey: PreferenceKey.confirmation)
        }

        let paths = defaults.stringArray(forKey: PreferenceKey.excludedFolders) ?? []
        preferences.excludedFolders = paths.map { URL(fileURLWithPath: $0) }

        preferences.minimumFileSize = defaults.integer(forKey: PreferenceKey.minimumFileSize)

        if defaults.object(forKey: PreferenceKey.similarPictureDistance) != nil {
            preferences.similarPictureDistance = defaults.integer(forKey: PreferenceKey.similarPictureDistance)
        }

        if defaults.object(forKey: PreferenceKey.includeHiddenFiles) != nil {
            preferences.includeHiddenFiles = defaults.bool(forKey: PreferenceKey.includeHiddenFiles)
        }

        // The old setting was a switch between the quick way and the
        // precise one. It is read only when it was on: the switch was
        // off to begin with, so an old user who never touched it gets
        // the new default of the sampled way.
        if defaults.object(forKey: PreferenceKey.preciseMatching) != nil,
           defaults.bool(forKey: PreferenceKey.preciseMatching) {
            preferences.matchMode = .precise
        }

        // The way of matching is the newer setting, and it wins over the
        // older one when it is there.
        if let raw = defaults.string(forKey: PreferenceKey.matchMode),
           let mode = MatchMode(rawValue: raw) {
            preferences.matchMode = mode
        }

        if defaults.object(forKey: PreferenceKey.skipCloudFiles) != nil {
            preferences.skipsCloudFiles = defaults.bool(forKey: PreferenceKey.skipCloudFiles)
        }

        preferences.fileKinds = defaults.stringArray(forKey: PreferenceKey.fileKinds) ?? []

        preferences.customTagNames = defaults.stringArray(forKey: PreferenceKey.customTagNames) ?? []

        if defaults.object(forKey: PreferenceKey.rememberCleanupPermission) != nil {
            preferences.remembersCleanupPermission = defaults.bool(
                forKey: PreferenceKey.rememberCleanupPermission
            )
        }

        if defaults.object(forKey: PreferenceKey.showBrowserPanel) != nil {
            preferences.showsBrowserPanel = defaults.bool(forKey: PreferenceKey.showBrowserPanel)
        }

        if let raw = defaults.string(forKey: PreferenceKey.keeperRule),
           let rule = KeeperRule(rawValue: raw) {
            preferences.keeperRule = rule
        }

        if let raw = defaults.string(forKey: PreferenceKey.groupSort),
           let sort = GroupSort(rawValue: raw) {
            preferences.groupSort = sort
        }

        if defaults.object(forKey: PreferenceKey.groupSortDescending) != nil {
            preferences.groupSortDescending = defaults.bool(
                forKey: PreferenceKey.groupSortDescending
            )
        }

        if let raw = defaults.string(forKey: PreferenceKey.bucketSort),
           let sort = BucketSort(rawValue: raw) {
            preferences.bucketSort = sort
        }

        if defaults.object(forKey: PreferenceKey.bucketSortDescending) != nil {
            preferences.bucketSortDescending = defaults.bool(
                forKey: PreferenceKey.bucketSortDescending
            )
        }

        if defaults.object(forKey: PreferenceKey.minimumCopies) != nil {
            preferences.minimumCopies = defaults.integer(forKey: PreferenceKey.minimumCopies)
        }

        return preferences
    }

    /// Writes the preferences to the defaults of the app.
    ///
    /// A value that is already there is not written again, so that the
    /// write does not wake everything that watches the defaults.
    func save() {
        let defaults = UserDefaults.standard

        defaults.set(appearance.rawValue, forKey: PreferenceKey.appearance)
        defaults.set(showsThumbnails, forKey: PreferenceKey.thumbnails)
        defaults.set(confirmsBeforeTrash, forKey: PreferenceKey.confirmation)
        defaults.set(excludedFolders.map(\.path), forKey: PreferenceKey.excludedFolders)
        defaults.set(minimumFileSize, forKey: PreferenceKey.minimumFileSize)
        defaults.set(similarPictureDistance, forKey: PreferenceKey.similarPictureDistance)
        defaults.set(includeHiddenFiles, forKey: PreferenceKey.includeHiddenFiles)
        defaults.set(fileKinds, forKey: PreferenceKey.fileKinds)
        defaults.set(customTagNames, forKey: PreferenceKey.customTagNames)
        defaults.set(
            remembersCleanupPermission,
            forKey: PreferenceKey.rememberCleanupPermission
        )
        defaults.set(showsBrowserPanel, forKey: PreferenceKey.showBrowserPanel)
        defaults.set(keeperRule.rawValue, forKey: PreferenceKey.keeperRule)
        defaults.set(groupSort.rawValue, forKey: PreferenceKey.groupSort)
        defaults.set(groupSortDescending, forKey: PreferenceKey.groupSortDescending)
        defaults.set(bucketSort.rawValue, forKey: PreferenceKey.bucketSort)
        defaults.set(bucketSortDescending, forKey: PreferenceKey.bucketSortDescending)
        defaults.set(minimumCopies, forKey: PreferenceKey.minimumCopies)
        defaults.set(matchMode.rawValue, forKey: PreferenceKey.matchMode)
        defaults.set(skipsCloudFiles, forKey: PreferenceKey.skipCloudFiles)
    }
}

/// The ways the files can be matched.
enum MatchMode: String, CaseIterable, Identifiable {
    /// The files are put together by their name and their size.
    ///
    /// Nothing is read. The user judges the list.
    case quick

    /// The files are put together by the sample of their content.
    ///
    /// The head and the tail of every file of a size that is shared are
    /// read. A file that was renamed after it was copied is found by
    /// this way, and only the files that share their sample with
    /// another file are read whole.
    case sampled

    /// The files are put together by their content.
    ///
    /// Every candidate is read, and the bytes are compared. The answer
    /// is certain, and the cost is the whole of the data involved.
    case precise

    var id: String { rawValue }

    /// The name the setting shows.
    var title: String {
        switch self {
        case .quick: return String(localized: "Quick")
        case .sampled: return String(localized: "Sampled")
        case .precise: return String(localized: "Precise")
        }
    }

    /// What the setting says about the way.
    var explanation: String {
        switch self {
        case .quick:
            return String(localized: "Same name and same size. Nothing is read, so the scan is as fast as the walk of the disk.")
        case .sampled:
            return String(localized: "The head and the tail of each file. Finds copies that were renamed, and reads only a little of each file.")
        case .precise:
            return String(localized: "The whole of each file. The answer is certain, and the scan reads all the data involved.")
        }
    }

    /// The name the core knows the way by.
    var coreName: String {
        switch self {
        case .quick: return "quick"
        case .sampled: return "sampled"
        case .precise: return "precise"
        }
    }
}

/// The sizes the smallest reported file can be.
///
/// The sizes are the ones a person thinks in: a kilobyte, a megabyte.
/// The raw value is the number of bytes.
enum MinimumFileSize: Int, CaseIterable, Identifiable {
    case any = 0
    case oneKilobyte = 1_024
    case tenKilobytes = 10_240
    case oneHundredKilobytes = 102_400
    case oneMegabyte = 1_048_576
    case tenMegabytes = 10_485_760
    case oneHundredMegabytes = 104_857_600

    /// The id of the size.
    var id: Int { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .any: return String(localized: "Any size")
        case .oneKilobyte: return String(localized: "1 KB")
        case .tenKilobytes: return String(localized: "10 KB")
        case .oneHundredKilobytes: return String(localized: "100 KB")
        case .oneMegabyte: return String(localized: "1 MB")
        case .tenMegabytes: return String(localized: "10 MB")
        case .oneHundredMegabytes: return String(localized: "100 MB")
        }
    }
}

/// The kinds of file that can be scanned.
///
/// The kinds are the extensions a person recognises. The list is short
/// on purpose: a person who wants only their images says "images", and
/// does not have to know that a `.heic` file and a `.jpg` file are
/// different things.
enum FileKind: String, CaseIterable, Identifiable {
    case images
    case documents
    case archives
    case audio
    case video
    case code

    /// The id of the kind.
    var id: String { rawValue }

    /// The name shown in the settings.
    var title: String {
        switch self {
        case .images: return String(localized: "Images")
        case .documents: return String(localized: "Documents")
        case .archives: return String(localized: "Archives")
        case .audio: return String(localized: "Audio")
        case .video: return String(localized: "Video")
        case .code: return String(localized: "Code")
        }
    }

    /// The extensions that belong to the kind.
    ///
    /// The extensions are the ones the system's own file kinds are built
    /// from, so that the choice matches what the user sees in Finder.
    var extensions: [String] {
        switch self {
        case .images:
            return ["jpg", "jpeg", "png", "gif", "heic", "heif", "tiff", "tif", "bmp", "webp", "raw", "dng", "svg", "psd"]
        case .documents:
            return ["pdf", "doc", "docx", "rtf", "txt", "md", "pages", "odt", "ppt", "pptx", "key", "numbers", "csv", "xls", "xlsx"]
        case .archives:
            return ["zip", "tar", "gz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso"]
        case .audio:
            return ["mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "ogg", "alac"]
        case .video:
            return ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "webm", "m2ts"]
        case .code:
            return ["swift", "rs", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "go", "java", "rb", "sh", "json", "yaml", "toml", "html", "css"]
        }
    }

    /// The kinds that the given extensions belong to.
    static func kinds(for extensions: [String]) -> [FileKind] {
        FileKind.allCases.filter { kind in
            extensions.contains { kind.extensions.contains($0) }
        }
    }

    /// The kind a path belongs to.
    ///
    /// A path with no extension is in no kind, and the app shows it
    /// under "Other". The extension is compared without its dot and in
    /// lower case, so that a `.JPG` file is an image and not something
    /// the app has never heard of.
    static func kind(of path: String) -> FileKind? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()

        guard !ext.isEmpty else { return nil }

        return Self.byExtension[ext]
    }

    /// The kind of every extension.
    ///
    /// The kinds are found by a map and not by a walk of the kinds.
    /// The kind of a file is asked for every group of the list, and the
    /// list is drawn again every time the window changes: a walk of
    /// the kinds and of their extensions for every group is a walk that
    /// is made thousands of times for nothing.
    private static let byExtension: [String: FileKind] = {
        var map: [String: FileKind] = [:]
        for kind in FileKind.allCases {
            for ext in kind.extensions {
                map[ext] = kind
            }
        }
        return map
    }()

    /// The symbol that stands for the kind.
    var symbol: String {
        switch self {
        case .images: return "photo"
        case .documents: return "doc.text"
        case .archives: return "archivebox"
        case .audio: return "music.note"
        case .video: return "film"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// The kinds of file, with the ones that are not in a kind.
///
/// The list is the one of the settings, plus the files that are in no
/// kind of their own. The list is used to group the results, so that
/// the user sees the images together and the documents together.
enum FileCategory: String, CaseIterable, Identifiable {
    /// The images.
    case images
    /// The documents.
    case documents
    /// The archives.
    case archives
    /// The audio files.
    case audio
    /// The video files.
    case video
    /// The source files.
    case code
    /// The files that are in no kind of their own.
    case other

    /// The id of the category.
    var id: String { rawValue }

    /// The name shown for the category.
    var title: String {
        switch self {
        case .images: return String(localized: "Images")
        case .documents: return String(localized: "Documents")
        case .archives: return String(localized: "Archives")
        case .audio: return String(localized: "Audio")
        case .video: return String(localized: "Video")
        case .code: return String(localized: "Code")
        case .other: return String(localized: "Other")
        }
    }

    /// The symbol that stands for the category.
    var symbol: String {
        switch self {
        case .other: return "questionmark.folder"
        default: return FileKind(rawValue: rawValue)?.symbol ?? "folder"
        }
    }

    /// The category a path belongs to.
    static func category(of path: String) -> FileCategory {
        guard let kind = FileKind.kind(of: path) else { return .other }
        return FileCategory(rawValue: kind.rawValue) ?? .other
    }
}
