import XCTest
@testable import Sift

/// Tests for choosing a new place to scan.
///
/// The user has to be able to scan another folder or another drive from
/// the main window. These tests check that the scope really changes and
/// that the new scan finds what is in the new place.
@MainActor
final class RescanTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// A second directory, with its own files.
    private var otherDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-rescan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("first", isDirectory: true)
        otherDirectory = base.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: otherDirectory, withIntermediateDirectories: true)

        model = AppModel()

        // The files have the same content and different names, so they
        // are only the same file when the content is compared. The test
        // is about the cleanup and not about the way the duplicates are
        // found.
        model.preferences.preciseMatching = true
    }

    override func tearDown() async throws {
        if let base = workDirectory?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
    }

    /// Writes the same file in two places.
    private func writePair() throws {
        let same = "the same content, over and over\n"
        try same.write(
            to: workDirectory.appendingPathComponent("one.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: otherDirectory.appendingPathComponent("two.txt"),
            atomically: true, encoding: .utf8
        )
    }

    /// Waits for the scan to finish.
    private func waitForScan() async {
        let deadline = Date().addingTimeInterval(20)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isScanning, "the scan did not finish in time")
    }

    /// A scan of a folder takes the place of the old scope.
    ///
    /// The drives that were picked are let go of, because the user has
    /// said where to look.
    func testScanningAFolderReplacesTheScope() async throws {
        try writePair()

        model.selectedVolumeIndices = [0]
        model.selectedFolders = [workDirectory]

        await model.scanFolders([otherDirectory])

        XCTAssertEqual(model.selectedFolders, [otherDirectory])
        XCTAssertTrue(model.selectedVolumeIndices.isEmpty)

        await await waitForScan()
    }

    /// A scan of a drive takes the place of the folders.
    func testScanningADriveReplacesTheFolders() async {
        model.selectedFolders = [workDirectory]
        model.selectedVolumeIndices = []

        await model.scanVolumes([0])

        XCTAssertEqual(model.selectedVolumeIndices, [0])
        XCTAssertTrue(model.selectedFolders.isEmpty)
    }

    /// The new scan finds what is in the new place.
    func testTheNewScanFindsTheNewFiles() async throws {
        try writePair()

        await model.scanFolders([workDirectory, otherDirectory])
        await await waitForScan()

        XCTAssertEqual(model.page.total, 1)
        XCTAssertEqual(model.page.groups.count, 1)
        XCTAssertEqual(model.page.groups[0].copyCount, 2)
    }

    /// The scope bar says what is being scanned.
    func testTheScopeNamesFollowTheScan() async throws {
        try writePair()

        await model.scanFolders([otherDirectory])

        XCTAssertEqual(model.scopeNames, [otherDirectory.lastPathComponent])
    }
}
