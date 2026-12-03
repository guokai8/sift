import XCTest
@testable import Sift

/// Tests for the filter that shows only the files of one kind.
///
/// The filter is made by the core, so that a page holds the groups
/// that match and not the groups that happen to be on the page.
@MainActor
final class KindFilterTests: XCTestCase {
    /// The store of the core.
    private var storePath: URL!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-kinds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        // One group of documents, one of code and one of images.
        for (name, content) in [
            ("one.pdf", "the same document"),
            ("two.pdf", "the same document"),
            ("one.swift", "the same code"),
            ("two.swift", "the same code"),
            ("one.png", "the same picture"),
            ("two.png", "the same picture"),
        ] {
            try content.write(
                to: workDirectory.appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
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

    /// The results can be narrowed down to one kind of file.
    ///
    /// The count the window shows is the count of what matches, so
    /// that the user knows the results have been filtered.
    func testTheResultsCanBeNarrowedDownToOneKind() async {
        await await scanAndWait()

        XCTAssertEqual(model.page.total, 3, "the scan did not find the three groups")

        await model.setResultKinds([.documents])
        XCTAssertEqual(model.page.total, 1, "the document was not the only one left")
        XCTAssertEqual(model.page.groups.first?.displayName, "one.pdf", "the wrong group is left")

        await model.setResultKinds([.code])
        XCTAssertEqual(model.page.total, 1, "the code was not the only one left")
        XCTAssertEqual(model.page.groups.first?.displayName, "one.swift", "the wrong group is left")

        await model.setResultKinds([.documents, .code])
        XCTAssertEqual(model.page.total, 2, "the two kinds are not both left")
    }

    /// The filter can be taken away.
    func testTheFilterCanBeTakenAway() async {
        await await scanAndWait()

        await model.setResultKinds([.documents])
        XCTAssertEqual(model.page.total, 1)

        await model.setResultKinds([])
        XCTAssertEqual(model.page.total, 3, "the filter was not taken away")
    }

    /// The buckets are filtered as well.
    func testTheBucketsAreFiltered() async {
        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .kind
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.totalBuckets, 3, "the scan did not find the three kinds")

        await model.setResultKinds([.documents])
        await model.reloadBuckets()
        XCTAssertEqual(model.bucketPage.totalBuckets, 1, "the other kinds were not filtered out")
        XCTAssertEqual(model.bucketPage.buckets.first?.label, ".pdf", "the wrong bucket is left")
    }

    /// An extension of the user's own narrows the results down too.
    ///
    /// The kinds of the settings cover the common file types. A user
    /// who wants one particular file type types the extension.
    func testAnExtensionOfTheUsersOwnFiltersTheResults() async {
        await await scanAndWait()

        await model.setCustomExtensions("pdf")
        XCTAssertEqual(model.page.total, 1, "the document was not the only one left")

        await model.setCustomExtensions("pdf, swift")
        XCTAssertEqual(model.page.total, 2, "the two extensions are not both left")

        // A leading dot does not change the meaning.
        await model.setCustomExtensions(".pdf")
        XCTAssertEqual(model.page.total, 1, "the leading dot changed the meaning")

        await model.setCustomExtensions("")
        XCTAssertEqual(model.page.total, 3, "the filter was not taken away")
    }

    /// A group of a kind that is not wanted is not picked.
    ///
    /// The bulk picking has to follow the filter, or the user clears
    /// away files they never asked about.
    func testTheBulkPickingFollowsTheFilter() async {
        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        await model.setResultKinds([.documents])
        await model.reloadBuckets()
        await model.selectAllBuckets()

        XCTAssertEqual(model.selectedCount, 1, "a file of another kind was picked")

        for path in model.selectedPaths {
            XCTAssertTrue(path.hasSuffix(".pdf"), "\(path) is not a document")
        }
    }
}
