import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests for the rules file.
///
/// The rules file is the way a person writes down what a cleanup should
/// do, so that the same cleanup can be run again. The file is JSON, and
/// it is read by the app and written by the app.
///
/// The tests use their own file and not the file of the app, so that a
/// test does not change the rules of the app that is being used.
@MainActor
final class RulesFileTests: XCTestCase {
    /// The file the tests read and write.
    private var file: URL!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-rules-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        file = base.appendingPathComponent("rules.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: file)
        try await super.tearDown()
    }

    /// Writes a file of text and reads it back.
    private func write(_ text: String) {
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// A file that is not there is not an error.
    ///
    /// There are no rules then, and the app works the way it always
    /// did. A missing file is the normal case.
    func testAFileThatIsNotThereIsNotAProblem() {
        let (rules, problem) = CleanupRules.load(from: file)

        XCTAssertNil(rules)
        XCTAssertNil(problem)
    }

    /// A file that is there and cannot be read is a problem.
    ///
    /// The user wrote the file and expects it to be used. A file that
    /// says something the app cannot read is said so, and not ignored.
    func testAFileThatCannotBeReadIsAProblem() {
        write("{ this is not json")

        let (rules, problem) = CleanupRules.load(from: file)

        XCTAssertNil(rules)
        XCTAssertNotNil(problem)
    }

    /// The rules are read back as they were written.
    func testTheRulesAreReadBackAsTheyWereWritten() {
        write("""
        {
            "keeper": "newest",
            "exclude": ["/Users/someone/Library"],
            "cleanup": {
                "paths": ["/Users/someone/Downloads"],
                "keeper": "shortest_path",
                "ignore": ["/Users/someone/Downloads/Keep"],
                "movesFiles": true
            }
        }
        """)

        let (rules, problem) = CleanupRules.load(from: file)

        XCTAssertNil(problem)
        XCTAssertEqual(rules?.keeper, "newest")
        XCTAssertEqual(rules?.exclude, ["/Users/someone/Library"])
        XCTAssertEqual(rules?.recipe?.paths, ["/Users/someone/Downloads"])
        XCTAssertEqual(rules?.recipe?.movesFiles, true)
        XCTAssertEqual(rules?.recipeKeeperRule, .shortestPath)
    }

    /// A cleanup without a folder is not a cleanup.
    ///
    /// There is nothing to scan, and the app says so rather than
    /// pretending that there is something to do.
    func testACleanupWithoutAFolderIsNotACleanup() {
        write("""
        {
            "cleanup": {
                "paths": [],
                "keeper": "newest"
            }
        }
        """)

        let (rules, _) = CleanupRules.load(from: file)

        XCTAssertNotNil(rules)
        XCTAssertNil(rules?.recipe)
    }

    /// A name the app does not know does not stop the app.
    ///
    /// The rule of a recipe that is not known is `nil`, and the app
    /// keeps the setting it has. A file with a wrong name in it must
    /// not make the app unusable.
    func testARuleThatIsNotKnownDoesNotStopTheApp() {
        write("""
        {
            "cleanup": {
                "paths": ["/Users/someone/Downloads"],
                "keeper": "the_oldest_one_of_them"
            }
        }
        """)

        let (rules, problem) = CleanupRules.load(from: file)

        XCTAssertNil(problem)
        XCTAssertNotNil(rules)
        XCTAssertNil(rules?.recipeKeeperRule)
    }

    /// The rules are written and read back.
    ///
    /// A rule the user made in the app has to survive being written
    /// down and read again.
    func testTheRulesAreWrittenAndReadBack() {
        let rules = CleanupRules(
            keeper: "newest",
            exclude: ["/Users/someone/Library"],
            cleanup: CleanupRules.Recipe(
                paths: ["/Users/someone/Downloads"],
                keeper: "newest",
                ignore: ["/Users/someone/Downloads/Keep"],
                movesFiles: true
            )
        )

        try? rules.save(to: file)

        let (read, problem) = CleanupRules.load(from: file)

        XCTAssertNil(problem)
        XCTAssertEqual(read, rules)
    }
}
