import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests for the Finder tags and for the rules that choose the keeper.
///
/// The tags are the ones macOS keeps for a file, in an extended
/// attribute. A test that writes a tag and reads it back proves that
/// the app and Finder see the same thing.
///
/// The keeper rules are checked against the core, because the core is
/// what refuses to move a file that has to stay.
@MainActor
final class TagTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()
        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-tags-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workDirectory)
        try await super.tearDown()
    }

    /// A tag that is written is read back.
    ///
    /// The attribute is the one the system uses, so a file tagged here
    /// shows the tag in Finder.
    func testATagIsWrittenAndReadBack() throws {
        let file = workDirectory.appendingPathComponent("one.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(FileTag.setTags(["Red"], of: file.path))
        XCTAssertEqual(FileTag.tags(of: file.path), ["Red"])

        // The system reads the same attribute, so the tag is the
        // system's tag and not the app's own.
        let values = try file.resourceValues(forKeys: [.tagNamesKey])
        XCTAssertEqual(values.tagNames, ["Red"])
    }

    /// More than one tag is kept.
    func testSeveralTagsAreKept() throws {
        let file = workDirectory.appendingPathComponent("two.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(FileTag.setTags(["Red", "Blue"], of: file.path))
        XCTAssertEqual(FileTag.tags(of: file.path), ["Blue", "Red"])
    }

    /// A tag is added without taking the other ones away.
    func testATagIsAddedWithoutLosingTheOthers() throws {
        let file = workDirectory.appendingPathComponent("three.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(FileTag.setTags(["Red"], of: file.path))
        XCTAssertTrue(FileTag.addTags(["Blue"], to: file.path))
        XCTAssertEqual(FileTag.tags(of: file.path), ["Blue", "Red"])
    }

    /// A tag is taken off without losing the other ones.
    func testATagIsRemovedWithoutLosingTheOthers() throws {
        let file = workDirectory.appendingPathComponent("four.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(FileTag.setTags(["Red", "Blue"], of: file.path))
        XCTAssertTrue(FileTag.removeTags(["Red"], from: file.path))
        XCTAssertEqual(FileTag.tags(of: file.path), ["Blue"])
    }

    /// A file with no tags says so.
    ///
    /// A file that was never tagged has no attribute at all, and that is
    /// not an error.
    func testAFileWithNoTagsHasNone() throws {
        let file = workDirectory.appendingPathComponent("five.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertEqual(FileTag.tags(of: file.path), [])
    }

    /// A file that is not there has no tags and does not crash.
    func testAFileThatIsNotThereHasNoTags() {
        let missing = workDirectory.appendingPathComponent("missing.txt").path
        XCTAssertEqual(FileTag.tags(of: missing), [])
    }

    /// The tags of the picked files are put on the files themselves.
    func testTheTagsOfThePickedFilesAreWritten() throws {
        let model = AppModel()
        let file = workDirectory.appendingPathComponent("six.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        model.addTags(["Green"], to: [file.path])

        XCTAssertEqual(FileTag.tags(of: file.path), ["Green"])
    }

    /// A tag of the user's own is written and kept in the settings.
    ///
    /// The name is the user's, and the menu still offers it after the
    /// files that carried it are gone.
    func testAMadeTagIsWrittenAndKept() throws {
        let model = AppModel()
        let file = workDirectory.appendingPathComponent("seven.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertTrue(model.makeTag(named: "To Review", on: [file.path]))
        XCTAssertEqual(FileTag.tags(of: file.path), ["To Review"])

        model.refreshKnownTagNames()
        XCTAssertTrue(model.knownTagNames.contains("To Review"))
        XCTAssertTrue(model.customTagNames.contains("To Review"))
    }

    /// A tag with no name is not made.
    func testAMadeTagWithNoNameIsRefused() throws {
        let model = AppModel()
        let file = workDirectory.appendingPathComponent("eight.txt")
        try "hello".write(to: file, atomically: true, encoding: .utf8)

        XCTAssertFalse(model.makeTag(named: "   ", on: [file.path]))
        XCTAssertEqual(FileTag.tags(of: file.path), [])
    }
}
