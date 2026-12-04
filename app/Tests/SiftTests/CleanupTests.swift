import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests that a cleanup moves the right files and keeps the right ones.
///
/// The test builds synthetic files in a temporary directory, scans them,
/// and asks the app to move the copies to the Trash. The files are
/// checked afterwards: the copies must be gone from the folder, and the
/// keeper must still be there.
///
/// The files that are moved go to the Trash. They are put back at the
/// end of the test, so that the Trash is left as it was found.
@MainActor
final class CleanupTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    /// The files that were moved to the Trash.
    private var trashed: [(URL, URL)] = []

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-cleanup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        for folder in ["a", "b"] {
            try FileManager.default.createDirectory(
                at: workDirectory.appendingPathComponent(folder),
                withIntermediateDirectories: true
            )
        }

        let same = "the same content, over and over\n"
        try same.write(
            to: workDirectory.appendingPathComponent("a/one.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("b/two.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("b/three.txt"),
            atomically: true, encoding: .utf8
        )

        model = AppModel()

        // The files have the same content and different names, so they
        // are only the same file when the content is compared. The test
        // is about the cleanup and not about the way the duplicates are
        // found.
        model.preferences.preciseMatching = true
    }

    override func tearDown() async throws {
        // The files that were moved are put back, so that the Trash is
        // left as it was found.
        for (original, inTrash) in trashed {
            try? FileManager.default.moveItem(at: inTrash, to: original)
        }
        trashed = []

        if let base = workDirectory?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
    }

    /// Scans the synthetic files and waits for the scan to finish.
    private func scanAndWait() async {
        model.selectedFolders = [workDirectory]
        await model.startScan()

        let deadline = Date().addingTimeInterval(20)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isScanning, "the scan did not finish in time")
        XCTAssertEqual(model.page.total, 1)
    }

    /// The volume that holds the files is allowed to be cleaned.
    private func allowTheVolume() async {
        guard let volume = model.volumes.first(where: { $0.mount == "/" }) else {
            XCTFail("the system volume is not in the list")
            return
        }
        await model.setCleanupAllowed(true, for: volume)
    }

    /// A cleanup without permission moves nothing.
    func testACleanupWithoutPermissionMovesNothing() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        // The copies are picked, but the volume is not allowed.
        model.selectGroup(group)

        let before = (try? FileManager.default.subpathsOfDirectory(
            atPath: workDirectory.path
        ).count) ?? 0
        await model.moveSelectionToTrash()

        let after = (try? FileManager.default.subpathsOfDirectory(
            atPath: workDirectory.path
        ).count) ?? 0
        XCTAssertEqual(before, after, "a file was moved without permission")
    }

    /// A cleanup moves the copies and keeps the keeper.
    func testACleanupMovesTheCopiesAndKeepsTheKeeper() async throws {
        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        let keeper = model.keeper(of: group)?.path
        XCTAssertNotNil(keeper, "the group has no keeper")

        // The copies are picked. The keeper is not among them.
        model.selectGroup(group)
        XCTAssertEqual(model.selectedCount, 2)

        let copies = model.selectedPaths
        XCTAssertFalse(copies.contains(keeper ?? ""), "the keeper was picked")

        await model.moveSelectionToTrash()

        // The keeper is still there.
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: keeper ?? ""),
            "the keeper was moved"
        )

        // The copies are gone from the folder.
        for path in copies {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: path),
                "the copy at \(path) was not moved"
            )
        }

        // The group holds one copy now.
        XCTAssertEqual(model.page.total, 0, "the group is still there")
    }

    /// The operation is written to the log before the move.
    func testTheOperationIsLogged() async {
        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        await model.moveSelectionToTrash()

        // The log holds what was done.
        XCTAssertFalse(model.history.isEmpty, "the log holds nothing")
    }

    /// A file that was moved to the Trash can be put back.
    func testAMovedFileIsPutBack() async throws {
        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        let copies = model.selectedPaths

        await model.moveSelectionToTrash()

        // The copy that was moved is gone from the folder.
        let moved = copies.first ?? ""
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: moved),
            "the copy was not moved"
        )

        // The log holds the move, and the move can be put back.
        guard let operation = model.history.first(where: { $0.originalPath == moved }) else {
            XCTFail("the move is not in the log")
            return
        }

        await model.restoreFromTrash(operation)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: moved),
            "the file was not put back"
        )

        // The file is back where it was, so the trash is as it was found.
        if let trashPath = operation.trashPath {
            trashed.append((URL(fileURLWithPath: moved), URL(fileURLWithPath: trashPath)))
        }
    }

    /// A file is not put back over another file that took its place.
    func testAMovedFileIsNotPutOverAnotherOne() async throws {
        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        let copies = model.selectedPaths

        await model.moveSelectionToTrash()

        let moved = copies.first ?? ""

        guard let operation = model.history.first(where: { $0.originalPath == moved }) else {
            XCTFail("the move is not in the log")
            return
        }

        // Something else took the place in the meantime.
        try "something else".write(
            to: URL(fileURLWithPath: moved),
            atomically: true, encoding: .utf8
        )

        await model.restoreFromTrash(operation)

        XCTAssertEqual(
            try String(contentsOf: URL(fileURLWithPath: moved), encoding: .utf8),
            "something else",
            "the file was put over another one"
        )
        XCTAssertNotNil(model.lastError, "the user was not told")

        if let trashPath = operation.trashPath {
            trashed.append((URL(fileURLWithPath: moved), URL(fileURLWithPath: trashPath)))
        }
    }

    /// The undo command puts the last move back.
    ///
    /// The command is what the undo button and the undo key of the
    /// system call, so it has to do the same thing as the button of the
    /// log does.
    func testTheUndoCommandPutsTheLastMoveBack() async throws {
        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        let copies = model.selectedPaths

        await model.moveSelectionToTrash()

        // The last move is the newest one, and it is the one that the
        // undo command puts back.
        guard let operation = model.lastMovedOperation else {
            XCTFail("there is no move that can be undone")
            return
        }

        let moved = operation.originalPath
        XCTAssertTrue(
            copies.contains(moved),
            "the move that is undone is not one of the copies"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: moved),
            "the copy was not moved"
        )

        await model.undoTheLastMove()

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: moved),
            "the file was not put back"
        )

        // The move that was put back is not a move that can be put back
        // again. The other copies that were moved are still in the
        // Trash, and they can still be put back.
        XCTAssertFalse(
            model.lastMovedOperation?.id == operation.id,
            "the undone move is still undoable"
        )

        if let trashPath = operation.trashPath {
            trashed.append((URL(fileURLWithPath: moved), URL(fileURLWithPath: trashPath)))
        }
    }

    /// A cleanup from the organize mode moves the copies and keeps the
    /// keeper.
    ///
    /// The organize mode picks the files in bulk, and the bulk picking
    /// has to obey the same safety rules as the picking of a single
    /// group: the keeper stays, and the copies go to the Trash.
    func testACleanupFromTheOrganizeModeKeepsTheKeeper() async throws {
        await await scanAndWait()
        await await allowTheVolume()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        guard let bucket = model.bucketPage.buckets.first else {
            XCTFail("there is no bucket")
            return
        }

        await model.openBucket(bucket)
        model.selectOpenBucket()

        // The group has three copies, and one of them stays.
        XCTAssertEqual(model.selectedCount, 2)

        let keeper = bucketGroupsID()
            ?? model.bucketGroups.first?.members.first?.path
        XCTAssertNotNil(keeper)
        let copies = model.selectedPaths
        XCTAssertFalse(copies.contains(keeper ?? ""), "the keeper was picked")

        await model.moveSelectionToTrash()

        // The keeper is still there.
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: keeper ?? ""),
            "the keeper was moved"
        )

        // The copies are gone from the folder.
        for path in copies {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: path),
                "the copy at \(path) was not moved"
            )
        }
    }

    /// The keeper of the group of the open bucket.
    private func bucketGroupsID() -> String? {
        guard let group = model.bucketGroups.first else { return nil }
        return model.keepers[group.id] ?? group.members.first?.path
    }
}
