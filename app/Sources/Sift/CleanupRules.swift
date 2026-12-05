import Foundation

/// The rules that say what a cleanup should do.
///
/// The rules are in a file of their own, so that a person can write
/// them down once and use them again. The file is JSON, because it is
/// the format that everything else on a Mac can read and write.
///
/// The file is at `~/Library/Application Support/Sift/rules.json`. It
/// does not have to be there: the app works without it.
struct CleanupRules: Codable, Equatable {
    /// The rule that chooses the copy that is kept.
    ///
    /// The name is the one the settings show: "newest", "oldest",
    /// "shortestPath", "longestPath", "firstVolume", "lastVolume".
    var keeper: String?

    /// The folders that are never scanned.
    var exclude: [String]?

    /// The kinds of file that are looked at.
    ///
    /// The names are the ones the settings show: "images", "documents",
    /// "archives", "audio", "video", "code". An empty list means every
    /// kind of file.
    var kinds: [String]?

    /// The smallest file that is looked at, in bytes.
    var minimumSize: Int?

    /// The recipe of a cleanup that can be run again.
    ///
    /// This is the part that makes a repeated cleanup one click: the
    /// folders to scan, the rule that keeps a copy, and the files that
    /// are never touched.
    var cleanup: Recipe?

    /// A cleanup that can be run again.
    struct Recipe: Codable, Equatable {
        /// The folders that are scanned.
        var paths: [String]

        /// The rule that chooses the copy that is kept.
        var keeper: String?

        /// The folders inside the scanned ones that are never touched.
        ///
        /// A folder that is named here is left alone, even when it is
        /// inside a folder that is scanned.
        var ignore: [String]?

        /// Whether the cleanup moves the files itself, or only shows
        /// what it would move.
        ///
        /// It is off to begin with. A recipe that moves files on its own
        /// is a recipe that can lose files, and the user says so
        /// explicitly.
        var movesFiles: Bool?
    }

    /// The file the rules are in.
    ///
    /// The file is in the folder of the app, so that it is where the
    /// user expects to find it and where the backups of the app are.
    static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Sift", isDirectory: true).appendingPathComponent("rules.json")
    }

    /// Reads the rules out of the file.
    ///
    /// A file that is not there is not an error: there are no rules then,
    /// and the app works the way it always did. A file that is there and
    /// cannot be read is an error, because the user wrote it and expects
    /// it to be used.
    static func load() -> (rules: CleanupRules?, problem: String?) {
        load(from: fileURL)
    }

    /// Reads the rules out of a given file.
    ///
    /// The tests use this, so that a test does not change the rules of
    /// the app that is being used.
    static func load(from url: URL) -> (rules: CleanupRules?, problem: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return (nil, nil)
        }

        do {
            let data = try Data(contentsOf: url)
            let rules = try JSONDecoder().decode(CleanupRules.self, from: data)
            return (rules, nil)
        } catch {
            let message = "The rules file could not be read: \(error.localizedDescription)"
            return (nil, message)
        }
    }

    /// Writes the rules to the file.
    func save() throws {
        try save(to: CleanupRules.fileURL)
    }

    /// Writes the rules to a given file.
    func save(to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)

        try data.write(to: url, options: .atomic)
    }

    /// The rule that chooses the keeper, as the app knows it.
    ///
    /// A name the app does not know is `nil`, and the app keeps its own
    /// setting then. A file with a wrong name in it does not stop the
    /// app from working.
    var keeperRule: KeeperRule? {
        guard let keeper else { return nil }
        return KeeperRule.allCases.first { $0.coreName == keeper || $0.rawValue == keeper }
    }

    /// The folders that are never scanned.
    var excludedFolders: [URL] {
        (exclude ?? []).map { URL(fileURLWithPath: $0) }
    }

    /// The recipe of a cleanup that can be run again.
    ///
    /// A recipe without a folder is not a recipe: there is nothing to
    /// scan, and the app says so.
    var recipe: CleanupRules.Recipe? {
        guard let cleanup, !cleanup.paths.isEmpty else { return nil }
        return cleanup
    }

    /// The rule of the recipe, as the app knows it.
    ///
    /// A name the app does not know is `nil`, and the app keeps its own
    /// setting then. A file with a wrong name in it does not stop the
    /// app from working.
    var recipeKeeperRule: KeeperRule? {
        guard let keeper = recipe?.keeper else { return nil }
        return KeeperRule.allCases.first { $0.coreName == keeper || $0.rawValue == keeper }
    }
}
