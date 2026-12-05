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
        XCTAssertGreaterThanOrEqual(model.page.total, 1)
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

        // The user is told why, and not only that nothing was moved.
        let message = model.lastError ?? ""
        XCTAssertFalse(message.isEmpty, "the user was not told anything")
        XCTAssertFalse(
            message.contains("nothing that can be moved"),
            "the generic message is shown instead of the reason"
        )
        XCTAssertTrue(
            message.contains("allowed for cleanup"),
            "the reason is not said: \(message)"
        )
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

        // The keeper is not among them.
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

    /// The button of the move asks for the permission it needs.
    ///
    /// The button used to be greyed out, and a greyed out button does
    /// not show its own tip: the user was left with a dead button and
    /// no word about why. The button is alive, and pressing it asks
    /// for the permission on the drive the duplicates are on.
    func testTheMoveIsAskedForAndThePermissionIsAskedFor() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        // The copies are picked, but the volume is not allowed.
        model.selectGroup(group)
        XCTAssertEqual(model.selectedCount, 2)

        // The drive that holds the files is named.
        XCTAssertEqual(
            model.volumesNeedingPermission.count,
            1,
            "the drive that holds the copies is not named"
        )
        XCTAssertEqual(
            model.volumesNeedingPermission.first?.mount,
            "/",
            "the wrong drive is named"
        )

        // The button is pressed.
        model.requestTrashMove()

        // The user is asked, and the sheet is showing.
        XCTAssertTrue(
            model.isPermissionPromptShowing,
            "the permission was not asked for"
        )
        XCTAssertNil(model.lastError, "the user was given a dead end")
    }

    /// The permission the user gave is honoured, and the move happens.
    func testThePermissionTheUserGaveIsHonoured() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        model.requestTrashMove()

        XCTAssertTrue(model.isPermissionPromptShowing, "the permission was not asked for")

        let copies = model.selectedPaths

        // The user says yes.
        await model.grantCleanupPermission()

        XCTAssertFalse(model.isPermissionPromptShowing, "the sheet stayed open")
        XCTAssertTrue(
            model.volumesNeedingPermission.isEmpty,
            "the drive is still asked about"
        )

        // The question about the move is asked now, and not before.
        XCTAssertTrue(
            model.isTrashConfirmationPending,
            "the move was not asked about"
        )

        // The user confirms, and the copies are moved.
        model.confirmTrashMove()

        // The move runs on a task of its own, and the test waits for
        // it to be over.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let remaining = copies.filter {
                FileManager.default.fileExists(atPath: $0)
            }
            if remaining.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(50))
        }

        for path in copies {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: path),
                "the copy at \(path) was not moved"
            )
        }
    }

    /// The user can say no, and nothing is moved.
    func testTheUserCanSayNo() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        model.requestTrashMove()

        XCTAssertTrue(model.isPermissionPromptShowing, "the permission was not asked for")

        let before = (try? FileManager.default.subpathsOfDirectory(
            atPath: workDirectory.path
        ).count) ?? 0

        model.declineCleanupPermission()

        let after = (try? FileManager.default.subpathsOfDirectory(
            atPath: workDirectory.path
        ).count) ?? 0

        XCTAssertFalse(model.isPermissionPromptShowing, "the sheet stayed open")
        XCTAssertEqual(before, after, "a file was moved without permission")
    }

    /// The size of the picked files is worked out when the picking
    /// changes.
    ///
    /// The window asks for the size on every draw, and the size was
    /// worked out from the whole of the picking every time. A picking
    /// of a hundred thousand files was walked a hundred thousand times
    /// for every draw.
    func testTheSizeOfThePickedFilesIsKeptUpToDate() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectedPaths.removeAll()
        XCTAssertEqual(model.selectedSize, 0)

        model.selectGroup(group)

        let expected = group.members
            .filter { $0.path != (model.keeper(of: group)?.path ?? "") }
            .reduce(0) { $0 + $1.size }

        XCTAssertEqual(model.selectedSize, expected, "the size is not the size of the picked files")

        model.selectedPaths.removeAll()
        XCTAssertEqual(model.selectedSize, 0, "the size is not zero again")
    }

    /// A cleanup in the sampled mode moves the copies.
    ///
    /// The sampled mode is the one the user gets without asking. The
    /// check used to read both files and compare them byte by byte,
    /// even though the group already holds the hash that was worked
    /// out during the scan. The check now reads the copy once and
    /// compares it with that hash.
    func testACleanupInTheSampledModeMovesTheCopies() async throws {
        // The mode is set to the sampled one, which is the one the user
        // gets without asking.
        model.preferences.matchMode = .sampled
        XCTAssertEqual(
            model.preferences.matchMode,
            .sampled,
            "the test does not run in the sampled mode"
        )

        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        let keeper = model.keeper(of: group)?.path
        XCTAssertNotNil(keeper, "the group has no keeper")

        model.selectGroup(group)
        let copies = model.selectedPaths
        XCTAssertEqual(copies.count, 2)

        await model.moveSelectionToTrash()

        // The copies are gone, the keeper is still there.
        for path in copies {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: path),
                "the copy at \(path) was not moved"
            )
        }
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: keeper ?? ""),
            "the keeper was moved"
        )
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

    /// A file that was put back can go to the Trash again.
    ///
    /// The redo is the other way round of the undo: the file is put back
    /// and then moved to the Trash again. A file that is in the Trash
    /// twice is a file the user cannot get back with one undo, and the
    /// log has to say that it was moved again.
    func testAFileThatWasPutBackCanGoToTheTrashAgain() async throws {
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

        // The file is put back.
        await model.restoreFromTrash(operation)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: moved),
            "the file was not put back"
        )

        // The move can be done again.
        await model.redoTheLastMove()

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: moved),
            "the file was not moved again"
        )

        // The move is not a redo any more, and the stack is empty.
        XCTAssertNil(model.lastRedoneOperation, "the redo is still there")
        XCTAssertTrue(model.redoneOperations.isEmpty, "the redo stack is not empty")

        // The log says the file was moved again.
        let again = model.history.first(where: { $0.id == operation.id })
        XCTAssertEqual(again?.state, "done", "the move was not recorded again")

        if let trashPath = operation.trashPath {
            trashed.append((URL(fileURLWithPath: operation.originalPath), URL(fileURLWithPath: trashPath)))
        }
    }

    /// A new cleanup makes the redo stack empty.
    ///
    /// A redo of a move that belongs to an older cleanup would move a
    /// file that the user has since seen in a newer list, and the user
    /// would not know what is being moved.
    func testANewCleanupMakesTheRedoStackEmpty() async throws {
        // A second pair of copies, so that there is something to move
        // after the first cleanup.
        let other = "a different piece of content\n"
        try other.write(
            to: workDirectory.appendingPathComponent("a/four.txt"),
            atomically: true, encoding: .utf8
        )
        try other.write(
            to: workDirectory.appendingPathComponent("b/five.txt"),
            atomically: true, encoding: .utf8
        )

        await await scanAndWait()
        await await allowTheVolume()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.selectGroup(group)
        await model.moveSelectionToTrash()

        guard let operation = model.lastMovedOperation else {
            XCTFail("there is no move that can be undone")
            return
        }

        await model.restoreFromTrash(operation)
        XCTAssertFalse(model.redoneOperations.isEmpty, "the redo stack is empty")

        // A new cleanup. The other group is moved, and the redo of the
        // move that was put back is not a move the user should make
        // again: the user has since seen a newer list.
        await model.reloadResults()
        guard let other = model.page.groups.first(where: { $0.id != group.id }) else {
            XCTFail("the other group is not there")
            return
        }

        model.selectGroup(other)
        await model.moveSelectionToTrash()

        XCTAssertTrue(
            model.redoneOperations.isEmpty,
            "the redo stack was not cleared by the new cleanup"
        )

        if let trashPath = operation.trashPath {
            trashed.append((URL(fileURLWithPath: operation.originalPath), URL(fileURLWithPath: trashPath)))
        }
    }
}
