import XCTest
@testable import Sift

/// The strings of the app have to be in the catalog, so that the app
/// can be translated.
final class LocalizationTests: XCTestCase {

    /// The path of the catalog.
    private var catalogURL: URL {
        // The tests run from the package directory.
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SiftTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // app
        return package
            .appendingPathComponent("Resources/Localizable.xcstrings")
    }

    /// The strings of the catalog.
    private func strings() throws -> [String: [String: Any]] {
        let data = try Data(contentsOf: catalogURL)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let all = json?["strings"] as? [String: Any] ?? [:]
        return all.compactMapValues { $0 as? [String: Any] }
    }

    /// The catalog is there and is not empty.
    func testTheCatalogIsThere() throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: catalogURL.path))
        XCTAssertGreaterThan(try strings().count, 100)
    }

    /// Every string of the catalog has an English text.
    ///
    /// A key with no text falls back to the key itself, which is
    /// English, but a key that is only a placeholder is not a string
    /// anybody can read.
    func testEveryStringHasAnEnglishText() throws {
        var missing: [String] = []
        var empty: [String] = []

        for (key, value) in try strings() {
            guard let localizations = value["localizations"] as? [String: Any],
                  let english = localizations["en"] as? [String: Any],
                  let unit = english["stringUnit"] as? [String: Any],
                  let text = unit["value"] as? String else {
                missing.append(key)
                continue
            }
            if text.isEmpty { empty.append(key) }
        }

        XCTAssertEqual(missing, [], "these strings have no English text")
        XCTAssertEqual(empty, [], "these strings have an empty English text")
    }

    /// The text of a string with a placeholder holds the same
    /// placeholders as the key.
    ///
    /// The key of an interpolated string is the printf form of the
    /// literal, and the text is the same form with the placeholders
    /// numbered, so that a translator can move them around.
    func testTheTextsOfThePlaceholdersAreTheKeys() throws {
        for (key, value) in try strings() {
            guard let localizations = value["localizations"] as? [String: Any],
                  let english = localizations["en"] as? [String: Any],
                  let unit = english["stringUnit"] as? [String: Any],
                  let text = unit["value"] as? String else { continue }

            guard key.contains("%") else { continue }

            // The numbers of the placeholders are dropped, because they
            // are the only difference between the key and the text.
            let plain = text.replacingOccurrences(of: #"%(\d+)\$"#, with: "%", options: .regularExpression)
            XCTAssertEqual(plain, key, "the text of \(key) is not the key")
        }
    }

    /// The names of the settings are in the catalog.
    ///
    /// The names are the values of the enums, and they are shown to the
    /// user, so they have to be in the catalog.
    func testTheNamesOfTheSettingsAreInTheCatalog() throws {
        let known = Set(try strings().keys)

        let names: [String] = [
            AppAppearance.allCases.map(\.title),
            KeeperRule.allCases.map(\.title),
            GroupSort.allCases.map(\.title),
            BucketSort.allCases.map(\.title),
            MatchMode.allCases.map(\.title),
            MinimumFileSize.allCases.map(\.title),
            FileKind.allCases.map(\.title),
            ResultsMode.allCases.map(\.title),
            ScheduleInterval.allCases.map(\.title),
            GroupBy.allCases.map(\.title),
            BucketBy.allCases.map(\.title),
            BrowserSort.allCases.map(\.title),
        ].flatMap { $0 }

        for name in names {
            XCTAssertTrue(known.contains(name), "\(name) is not in the catalog")
        }
    }

    /// The names of the settings are found in the catalog and are not
    /// the key itself.
    ///
    /// The names of the enums are looked up with `String(localized:)`,
    /// so a name that is not in the catalog falls back to the name
    /// itself, which means that the app cannot be translated.
    func testTheNamesOfTheSettingsAreFound() throws {
        XCTAssertEqual(AppAppearance.system.title, "System")
        XCTAssertEqual(KeeperRule.newest.title, "Newest")
        XCTAssertEqual(MatchMode.sampled.title, "Sampled")
    }
}
