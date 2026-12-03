import XCTest
@testable import Sift

/// Tests for the order the results are shown in.
///
/// The user wants to see the biggest duplicates first, and sometimes
/// the smallest ones first. The order is made by the core, so that the
/// page holds the groups that are in the right place and not the groups
/// that happen to be on the page.
///
/// The tests build groups of different sizes, and check that the order
/// is the one that was asked for, in both directions.
@MainActor
final class SortTests: XCTestCase {
    /// The store of the core.
    private var storePath: URL!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    /// The number of groups the tests build.
    private let groupCount = 8

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-sort-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        // Every group has its own size, so that the order by size is
        // the order of the group numbers.
        for group in 0..<groupCount {
            let content = String(repeating: "x", count: (group + 1) * 100) + "\n"
            for copy in 0..<2 {
                let url = workDirectory.appendingPathComponent(
                    "group\(group)-copy\(copy).txt",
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

    /// The groups can be put in order by size, in both directions.
    ///
    /// The biggest group comes first by default, and the smallest one
    /// comes first when the order is turned over.
    func testTheGroupsCanBePutInOrderBySize() async {
        await await scanAndWait()

        await model.setGroupSort(.size)
        XCTAssertEqual(model.page.groups.map(\.size), sizesDescending(), "the sizes are not in order")

        await model.setGroupSortDescending(true)
        XCTAssertEqual(model.page.groups.map(\.size), sizesAscending(), "the sizes are not in order the other way round")
    }

    /// The order of the groups survives a change of the page.
    ///
    /// The order is made by the core, so that the page holds the
    /// groups that are in the right place. A group that is on the
    /// second page has to be smaller than the ones on the first page
    /// when the order is the other way round.
    func testTheOrderHoldsOverThePages() async {
        await await scanAndWait()

        await model.setGroupSort(.size)
        await model.setGroupSortDescending(true)

        var seen: [UInt64] = []
        while true {
            seen.append(contentsOf: model.page.groups.map(\.size))
            guard model.hasMoreGroups else { break }
            await model.loadMore()
        }

        XCTAssertEqual(seen, sizesAscending(), "the order changed from one page to the next")
    }

    /// The buckets can be put in order.
    ///
    /// The buckets are ordered by the space that can be freed by
    /// default, and the user can ask for the order by the number of
    /// files.
    func testTheBucketsCanBePutInOrder() async throws {
        // A folder with many small groups and a folder with one big
        // one, so that the two orders are not the same.
        let small = workDirectory.appendingPathComponent("small", isDirectory: true)
        let big = workDirectory.appendingPathComponent("big", isDirectory: true)
        try FileManager.default.createDirectory(at: small, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)

        for group in 0..<5 {
            let content = "small group \(group)\n"
            for copy in 0..<2 {
                try content.write(
                    to: small.appendingPathComponent("s\(group)-\(copy).txt"),
                    atomically: true,
                    encoding: .utf8
                )
            }
        }

        let content = String(repeating: "y", count: 100_000) + "\n"
        for copy in 0..<2 {
            try content.write(
                to: big.appendingPathComponent("b\(copy).txt"),
                atomically: true,
                encoding: .utf8
            )
        }

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        // The folder of the groups of the test itself is a bucket as
        // well, so the buckets are the three of them.
        XCTAssertEqual(model.bucketPage.buckets.count, 3)

        // By the space that can be freed: the big folder comes first.
        await model.setBucketSort(.freed)
        XCTAssertEqual(
            model.bucketPage.buckets.map(\.label),
            ["big", "files", "small"],
            "the buckets are not in the order of the space that can be freed"
        )

        // By the number of files: the folder with the most files comes
        // first, and it is not the one with the most space to free.
        await model.setBucketSort(.files)
        XCTAssertEqual(
            model.bucketPage.buckets.map(\.label),
            ["files", "small", "big"],
            "the buckets are not in the order of the number of files"
        )

        // The other way round.
        await model.setBucketSortDescending(true)
        XCTAssertEqual(
            model.bucketPage.buckets.map(\.label),
            ["big", "small", "files"],
            "the buckets are not in the other order"
        )
    }

    /// The sizes of the groups, from the biggest to the smallest.
    private func sizesDescending() -> [UInt64] {
        (1...groupCount).reversed().map { UInt64($0 * 100 + 1) }
    }

    /// The sizes of the groups, from the smallest to the biggest.
    private func sizesAscending() -> [UInt64] {
        (1...groupCount).map { UInt64($0 * 100 + 1) }
    }
}
