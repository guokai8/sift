import XCTest
@testable import Sift

/// Tests for the removal of the older copies of a file.
///
/// The keeper rule decides which copy stays. The rule "Newest" keeps
/// the copy with the newest time of change, and the older copies are
/// the ones that are picked for removal.
@MainActor
final class OlderVersionsTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-older-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        model = AppModel()

        // The copies have different names and the same content, so they
        // are only the same file when the content is compared. The test
        // is about the rule that keeps the newest copy, and not about
        // the way the duplicates are found.
        model.preferences.preciseMatching = true
    }

    override func tearDown() async throws {
        if let base = workDirectory?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
    }

    /// Writes a file with a given time of change.
    ///
    /// The time of change is set by hand, so that the copy that is the
    /// newest is known before the scan.
    private func write(_ name: String, modified: Date) throws {
        let path = workDirectory.appendingPathComponent(name)
        try "the same content".write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: modified],
            ofItemAtPath: path.path
        )
    }

    /// Scans the synthetic files and waits for the scan to finish.
    private func scanAndWait() async {
        model.selectedFolders = [workDirectory]
        await model.startScan()

        let deadline = Date().addingTimeInterval(60)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isScanning, "the scan did not finish in time")
    }

    /// The rule "Newest" keeps the newest copy and picks the older ones.
    ///
    /// This is what the user wants when they ask for the older versions
    /// to be removed.
    func testTheNewestCopyIsKeptAndTheOlderOnesArePicked() async throws {
        let now = Date()
        try write("report-draft.pdf", modified: now.addingTimeInterval(-86400 * 30))
        try write("report.pdf", modified: now.addingTimeInterval(-86400 * 60))
        try write("report-final.pdf", modified: now)

        await model.setKeeperRule(.newest)
        await await scanAndWait()

        XCTAssertEqual(model.page.total, 1, "the scan did not find the group")

        await model.selectAllBuckets()

        XCTAssertEqual(model.selectedCount, 2, "the older copies were not picked")
        XCTAssertFalse(model.selectedPaths.contains(workDirectory.appendingPathComponent("report-final.pdf").path),
                       "the newest copy was picked")
        XCTAssertTrue(model.selectedPaths.contains(workDirectory.appendingPathComponent("report-draft.pdf").path),
                      "the older copy was not picked")
    }

    /// The rule "Oldest" keeps the oldest copy instead.
    ///
    /// The rule is the other way round, and the user picks it when the
    /// first version is the one to keep.
    func testTheOldestCopyIsKeptWhenTheRuleSaysSo() async throws {
        let now = Date()
        try write("report-draft.pdf", modified: now.addingTimeInterval(-86400 * 30))
        try write("report-final.pdf", modified: now)

        await model.setKeeperRule(.oldest)
        await await scanAndWait()

        await model.selectAllBuckets()

        XCTAssertEqual(model.selectedCount, 1, "the newer copy was not picked")
        XCTAssertFalse(model.selectedPaths.contains(workDirectory.appendingPathComponent("report-draft.pdf").path),
                       "the oldest copy was picked")
    }

    /// The action that removes the older versions picks them in one go.
    ///
    /// The user does not have to set the rule and pick the files by
    /// hand: the action does both.
    func testTheOlderVersionsArePickedInOneGo() async throws {
        let now = Date()
        try write("report-draft.pdf", modified: now.addingTimeInterval(-86400 * 30))
        try write("report.pdf", modified: now.addingTimeInterval(-86400 * 60))
        try write("report-final.pdf", modified: now)

        await model.setResultsMode(.groups)
        await await scanAndWait()

        await model.selectOlderVersions()

        XCTAssertEqual(model.selectedCount, 2, "the older copies were not picked")
        XCTAssertFalse(model.selectedPaths.contains(workDirectory.appendingPathComponent("report-final.pdf").path),
                       "the newest copy was picked")
        XCTAssertTrue(model.selectedPaths.contains(workDirectory.appendingPathComponent("report-draft.pdf").path),
                      "the older copy was not picked")

        // The rule is left as the newest, so that the next scan keeps
        // the newest copies as well.
        XCTAssertEqual(model.preferences.keeperRule, .newest)
    }

    /// The rule that keeps the copy with the shortest path.
    func testTheShortestPathIsKept() async throws {
        let now = Date()
        try write("a.pdf", modified: now)
        try write("a.pdf", modified: now)

        // The second copy is in a deeper folder, so that the paths are
        // of different lengths.
        let deep = workDirectory.appendingPathComponent("deeper", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        let deepPath = deep.appendingPathComponent("a.pdf")
        try "the same content".write(to: deepPath, atomically: true, encoding: .utf8)

        await model.setKeeperRule(.shortestPath)
        await await scanAndWait()

        await model.selectAllBuckets()

        XCTAssertEqual(model.selectedCount, 1, "the wrong copy was picked")
        XCTAssertTrue(model.selectedPaths.contains(deepPath.path),
                      "the copy with the longest path was kept")
    }
}
