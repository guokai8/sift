import XCTest
@testable import Sift

/// Tests for the organize mode.
///
/// The organize mode groups the duplicates into buckets, so that the
/// user can pick a whole folder or a whole kind at a time. The buckets
/// are made of every group the scan found, not only of the ones on the
/// page of the list.
///
/// The tests build synthetic files in a temporary directory, scan them,
/// and check that the buckets are right and that the picking works.
@MainActor
final class OrganizeTests: XCTestCase {
    /// The store of the core.
    private var storePath: URL!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-organize-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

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

    /// Writes two copies of the same content in one folder.
    ///
    /// The copies have different names, so that a group of them is a
    /// group of two files and not one file that is written twice.
    private func writePair(
        _ content: String,
        _ folder: String,
        _ first: String,
        _ second: String
    ) throws {
        let directory = workDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for name in [first, second] {
            try content.write(
                to: directory.appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }
    }

    /// The buckets are made of every group, not only of the ones on the
    /// page of the list.
    ///
    /// The buckets are the whole point of the mode: a group that is on
    /// the second page of the list has to be in a bucket that is on the
    /// first page, or the user cannot reach it.
    func testTheBucketsHoldEveryGroup() async throws {
        for group in 0..<150 {
            try writePair(
                "the content of group \(group)\n",
                "folder\(group % 3)",
                "group\(group)-a.txt",
                "group\(group)-b.txt"
            )
        }

        await await scanAndWait()

        await model.setResultsMode(.organize)

        // Three folders, three buckets.
        XCTAssertEqual(model.bucketPage.buckets.count, 3)

        // Every group is in one of them.
        let held = model.bucketPage.buckets.reduce(0) { $0 + $1.groupCount }
        XCTAssertEqual(held, 150, "some groups are in no bucket")
    }

    /// A bucket holds the groups whose copies are in its folder.
    func testABucketHoldsTheGroupsOfItsFolder() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")
        try writePair("world\n", "beta", "two-a.txt", "two-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.buckets.count, 2)

        let alpha = model.bucketPage.buckets.first { $0.label == "alpha" }
        XCTAssertNotNil(alpha)
        XCTAssertEqual(alpha?.groupCount, 1)

        // The groups of the bucket are read when it is opened.
        guard let alpha else { return }
        await model.openBucket(alpha)
        XCTAssertEqual(model.bucketGroups.count, 1)
        XCTAssertEqual(model.bucketGroups.first?.members.count, 2)
    }

    /// The buckets can be made by the name of the file.
    func testTheBucketsCanBeMadeByName() async throws {
        // The same name in two folders: the buckets by name hold both
        // copies of one file, wherever they are.
        for folder in ["alpha", "beta"] {
            let directory = workDirectory.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "hello\n".write(
                to: directory.appendingPathComponent("same.txt"),
                atomically: true,
                encoding: .utf8
            )
        }

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .name
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.buckets.count, 1)
        XCTAssertEqual(model.bucketPage.buckets.first?.label, "same.txt")
    }

    /// The buckets can be made by the kind of the file.
    func testTheBucketsCanBeMadeByKind() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")
        try writePair("world\n", "alpha", "two-a.png", "two-b.png")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .kind
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.buckets.count, 2)

        let labels = Set(model.bucketPage.buckets.map(\.label))
        XCTAssertTrue(labels.contains(".txt"))
        XCTAssertTrue(labels.contains(".png"))
    }

    /// The keepers are never picked.
    ///
    /// The keeper of a group is the copy that stays. A bulk picking
    /// that picked the keeper would move the last copy of a file.
    func testTheKeepersAreNotPicked() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        guard let bucket = model.bucketPage.buckets.first else {
            XCTFail("there is no bucket")
            return
        }

        await model.openBucket(bucket)
        model.selectOpenBucket()

        let keeper = model.keepers[bucketGroupsID()] ?? model.bucketGroups.first?.members.first?.path
        XCTAssertEqual(model.selectedCount, 1, "the keeper was picked")
        XCTAssertNotEqual(model.selectedPaths.first, keeper)
    }

    /// The id of the group of the open bucket.
    private func bucketGroupsID() -> UInt64 {
        model.bucketGroups.first?.id ?? 0
    }

    /// Picking every bucket picks every duplicate of the scan.
    func testPickingEveryBucketPicksEveryDuplicate() async throws {
        for group in 0..<20 {
            try writePair(
                "the content of group \(group)\n",
                "folder\(group % 4)",
                "group\(group)-a.txt",
                "group\(group)-b.txt"
            )
        }

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        await model.selectAllBuckets()

        // Twenty groups of two copies: one copy of each stays.
        XCTAssertEqual(model.selectedCount, 20)
    }

    /// The picking survives the bucket being closed.
    ///
    /// A picked file is moved when the user says so, and the user may
    /// have closed the bucket in between. The file that was picked is
    /// still moved.
    func testThePickingSurvivesTheBucketBeingClosed() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        guard let bucket = model.bucketPage.buckets.first else {
            XCTFail("there is no bucket")
            return
        }

        await model.openBucket(bucket)
        model.selectOpenBucket()
        XCTAssertEqual(model.selectedCount, 1)

        await model.closeBucket()

        XCTAssertEqual(model.selectedCount, 1)
        XCTAssertFalse(model.selectionPayload().isEmpty)
    }

    /// One bucket can be picked without opening it.
    ///
    /// The context menu of a bucket picks it, and the list is not
    /// disturbed by the pick: the bucket that is open stays the one
    /// that is open.
    func testOneBucketCanBePickedWithoutOpeningIt() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")
        try writePair("world\n", "beta", "two-a.txt", "two-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.buckets.count, 2)

        guard let alpha = model.bucketPage.buckets.first(where: { $0.label == "alpha" }) else {
            XCTFail("there is no bucket for alpha")
            return
        }

        await model.selectBucket(alpha)

        // One group of two copies: one copy stays.
        XCTAssertEqual(model.selectedCount, 1)
        XCTAssertNil(model.openBucketKey, "the bucket was opened")

        // The picked file is the one of alpha.
        let picked = model.selectedPaths.first ?? ""
        XCTAssertTrue(picked.contains("alpha"), "\(picked) is not in alpha")
    }

    /// A bucket can be unpicked.
    ///
    /// The picking of one bucket does not touch the picking of the
    /// others.
    func testABucketCanBeUnpicked() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")
        try writePair("world\n", "beta", "two-a.txt", "two-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        guard let alpha = model.bucketPage.buckets.first(where: { $0.label == "alpha" }),
              let beta = model.bucketPage.buckets.first(where: { $0.label == "beta" }) else {
            XCTFail("there is no bucket")
            return
        }

        await model.selectBucket(alpha)
        await model.selectBucket(beta)
        XCTAssertEqual(model.selectedCount, 2)

        await model.deselectBucket(alpha)
        XCTAssertEqual(model.selectedCount, 1)

        let picked = model.selectedPaths.first ?? ""
        XCTAssertTrue(picked.contains("beta"), "\(picked) is not in beta")
    }

    /// Picking everything picks the keepers as well when they are asked
    /// for.
    ///
    /// The keepers are left out of a normal picking, because the keeper
    /// is the copy that stays. The person who wants to look at all the
    /// copies at once asks for them.
    func testPickingEverythingCanIncludeTheKeepers() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        await model.selectAllBuckets()
        XCTAssertEqual(model.selectedCount, 1, "the keeper was picked")

        model.deselectAll()
        await model.selectEverythingBuckets()
        XCTAssertEqual(model.selectedCount, 2, "the keeper was left out")
    }

    /// Picking everything picks the files of every bucket.
    ///
    /// The picking of everything is done by the core in one go, so that
    /// it does not cost a read of the whole result set for every
    /// bucket. The result has to be the same either way.
    func testPickingEverythingPicksEveryBucketAtOnce() async throws {
        for group in 0..<12 {
            try writePair(
                "the content of group \(group)\n",
                "folder\(group % 3)",
                "group\(group)-a.txt",
                "group\(group)-b.txt"
            )
        }

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        XCTAssertEqual(model.bucketPage.buckets.count, 3)

        await model.selectAllBuckets()

        // Twelve groups of two copies: one copy of each stays.
        XCTAssertEqual(model.selectedCount, 12)

        // Every picked file is in the payload the core is given, with
        // the group it belongs to.
        let payload = model.selectionPayload()
        XCTAssertEqual(payload.count, 12)

        for entry in payload {
            XCTAssertNotNil(entry["group"])
            XCTAssertNotNil(entry["path"])
        }
    }
}
