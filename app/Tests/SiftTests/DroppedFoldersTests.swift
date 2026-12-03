import XCTest
import SwiftUI
import AppKit
import UniformTypeIdentifiers
@testable import Sift

/// Tests for the folders that were dropped on the window.
///
/// A dropped item does not carry its path: it carries a name, and the
/// name is not a path. The tests check that the path is asked for and
/// that the item that is not a folder is left out.
@MainActor
final class DroppedFoldersTests: XCTestCase {
    /// The directory the folders live in.
    private var workDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()

        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workDirectory)
        try await super.tearDown()
    }

    /// A dropped folder is found by its path and not by its name.
    ///
    /// The name of a dropped item is the name of the folder and not
    /// the path of it, and a path made of a name alone points at
    /// nothing.
    func testADroppedFolderIsFoundByItsPath() async throws {
        let folder = workDirectory.appendingPathComponent("a_folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let provider = NSItemProvider(item: folder as NSURL, typeIdentifier: UTType.fileURL.identifier)

        let folders = await DroppedFolders.load(from: [provider])

        XCTAssertEqual(folders, [folder])
    }

    /// A dropped file is not a folder and is left out.
    func testADroppedFileIsLeftOut() async throws {
        let file = workDirectory.appendingPathComponent("a_file.txt")
        try "content".write(to: file, atomically: true, encoding: .utf8)

        let provider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)

        let folders = await DroppedFolders.load(from: [provider])

        XCTAssertTrue(folders.isEmpty)
    }

    /// A folder that does not exist is left out.
    ///
    /// The item says it is a file, but the file is not there. The path
    /// is asked for and it is right, and the folder is not there, and
    /// nothing is scanned.
    func testAFolderThatIsNotThereIsLeftOut() async {
        let missing = workDirectory.appendingPathComponent("missing", isDirectory: true)

        let provider = NSItemProvider(item: missing as NSURL, typeIdentifier: UTType.fileURL.identifier)

        let folders = await DroppedFolders.load(from: [provider])

        XCTAssertTrue(folders.isEmpty)
    }

    /// An item that carries nothing is left out.
    func testAnItemThatCarriesNothingIsLeftOut() async {
        let provider = NSItemProvider(object: "just text" as NSString)

        let folders = await DroppedFolders.load(from: [provider])

        XCTAssertTrue(folders.isEmpty)
    }

    /// Several folders are found, and the order they were dropped in is
    /// kept.
    func testSeveralFoldersAreFoundInOrder() async throws {
        let first = workDirectory.appendingPathComponent("first", isDirectory: true)
        let second = workDirectory.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)

        let providers = [
            NSItemProvider(item: first as NSURL, typeIdentifier: UTType.fileURL.identifier),
            NSItemProvider(item: second as NSURL, typeIdentifier: UTType.fileURL.identifier),
        ]

        let folders = await DroppedFolders.load(from: providers)

        XCTAssertEqual(folders, [first, second])
    }
}
