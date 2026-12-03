import XCTest
@testable import Sift

/// Tests for picking a whole kind of file at once.
///
/// The user wants to get rid of the duplicates of one kind of file in
/// one go, and not one group at a time. The box in the heading of a
/// kind picks every duplicate of that kind and leaves the keeper of
/// every group alone.
@MainActor
final class CategoryPickerTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The store of the core.
    private var storePath: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-category-picker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        // Three groups of pictures and two groups of documents.
        for group in 0..<3 {
            let content = "the same picture \(group)\n"
            for copy in 0..<2 {
                let url = workDirectory.appendingPathComponent(
                    "photo\(group)-\(copy).jpg",
                    isDirectory: false
                )
                try content.write(to: url, atomically: true, encoding: .utf8)
            }
        }

        for group in 0..<2 {
            let content = "the same document \(group)\n"
            for copy in 0..<2 {
                let url = workDirectory.appendingPathComponent(
                    "note\(group)-\(copy).txt",
                    isDirectory: false
                )
                try content.write(to: url, atomically: true, encoding: .utf8)
            }
        }

        model = AppModel()
    }

    override func tearDown() async throws {
        if let base = storePath?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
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

    /// A kind of file can be picked in one go.
    ///
    /// The pictures are picked and the documents are not, and the keeper
    /// of every group stays where it is.
    func testAWholeKindIsPickedAtOnce() async {
        await scanAndWait()

        await model.selectCategory(.images)

        let images = model.sections.first { $0.category == .images }
        XCTAssertEqual(images?.groupCount, 3)

        // Every group of the kind has its extra copy picked, and its
        // first copy left alone.
        for group in images?.groups ?? [] {
            let keeper = model.keeper(of: group)?.path
            let others = group.members.filter { $0.path != keeper }

            XCTAssertEqual(others.count, 1)
            XCTAssertTrue(
                others.allSatisfy { model.selectedPaths.contains($0.path) },
                "a duplicate of the kind was not picked"
            )
            XCTAssertFalse(
                model.selectedPaths.contains(keeper ?? ""),
                "the keeper of a group was picked"
            )
        }

        // The documents are not picked.
        let documents = model.sections.first { $0.category == .documents }
        for group in documents?.groups ?? [] {
            let keeper = model.keeper(of: group)?.path
            let others = group.members.filter { $0.path != keeper }
            XCTAssertFalse(
                others.contains { model.selectedPaths.contains($0.path) },
                "a duplicate of another kind was picked"
            )
            XCTAssertFalse(model.selectedPaths.contains(keeper ?? ""))
        }
    }

    /// The box of the heading says that the kind is picked.
    func testTheBoxSaysThatTheKindIsPicked() async {
        await scanAndWait()

        XCTAssertFalse(model.isCategorySelected(.images))

        await model.selectCategory(.images)

        XCTAssertTrue(model.isCategorySelected(.images))
        XCTAssertFalse(model.isCategorySelected(.documents))
    }

    /// A kind of file can be unpicked again.
    func testAWholeKindIsUnpickedAgain() async {
        await scanAndWait()

        await model.selectCategory(.images)
        XCTAssertFalse(model.selectedPaths.isEmpty)

        await model.deselectCategory(.images)

        XCTAssertTrue(model.selectedPaths.isEmpty, "a duplicate was left picked")
        XCTAssertFalse(model.isCategorySelected(.images))
    }

    /// A kind that holds nothing is not picked.
    func testAKindWithNothingInItIsNotPicked() async {
        await scanAndWait()

        XCTAssertFalse(model.isCategorySelected(.video))
        XCTAssertFalse(model.isCategorySelected(.audio))
    }
}
