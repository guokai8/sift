import XCTest
@testable import Sift

/// Tests for the pages of the results.
///
/// The pages are read from the core, and the core paginates over
/// groups. A page that held rows instead of groups would hold fewer
/// groups than it says, and would cut the last group of the page in
/// half.
///
/// The tests build more groups than a page holds, and check that every
/// group is whole, that no group is on two pages, and that the count
/// that is shown is the count of everything.
@MainActor
final class PaginationTests: XCTestCase {
    /// The store of the core.
    private var storePath: URL!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    /// The number of groups the tests build.
    ///
    /// It is more than a page holds, so that the pages have to be
    /// several.
    private let groupCount = 120

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        // Every group has three copies of its own content, so that a
        // page that held rows would hold a third of the groups it says
        // it holds.
        for group in 0..<groupCount {
            let content = "the content of group \(group)\n"
            for copy in 0..<3 {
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

    /// A page holds groups and not rows.
    ///
    /// A page of a hundred groups of three copies is three hundred
    /// rows. The page holds a hundred groups, and every one of them has
    /// all three of its copies.
    func testAPageHoldsGroupsAndNotRows() async {
        await await scanAndWait()

        XCTAssertEqual(model.page.total, UInt64(groupCount))
        XCTAssertEqual(model.page.groups.count, AppModel.pageSize)

        for group in model.page.groups {
            XCTAssertEqual(
                group.members.count,
                3,
                "group \(group.id) was cut in half"
            )
        }
    }

    /// Every group is on one of the pages, and only on one.
    func testEveryGroupIsOnOnePageOnly() async {
        await await scanAndWait()

        var seen: Set<UInt64> = []
        var pages = 0

        while true {
            pages += 1
            XCTAssertLessThan(pages, 10, "the pages did not end")

            // The pages grow, so only the groups that are new are
            // looked at.
            let fresh = model.page.groups.dropFirst(seen.count)

            for group in fresh {
                XCTAssertTrue(
                    seen.insert(group.id).inserted,
                    "group \(group.id) is on two pages"
                )
                XCTAssertEqual(group.members.count, 3, "group \(group.id) was cut in half")
            }

            guard model.hasMoreGroups else { break }
            await model.loadMore()
        }

        XCTAssertEqual(seen.count, groupCount, "some groups were never shown")
        XCTAssertEqual(pages, 2, "the groups took the wrong number of pages")
    }

    /// The count that is shown is the count of everything.
    ///
    /// The core counts every group that matches, and not only the ones
    /// on the page. The count is therefore the same before and after
    /// another page is read.
    func testTheCountIsTheCountOfEverything() async {
        await await scanAndWait()

        let total = model.page.total
        let files = model.page.files
        let freed = model.page.duplicateData

        XCTAssertEqual(total, UInt64(groupCount))
        XCTAssertEqual(files, UInt64(groupCount * 3))

        await model.loadMore()

        XCTAssertEqual(model.page.total, total, "the count grew when a page was read")
        XCTAssertEqual(model.page.files, files, "the file count grew when a page was read")
        XCTAssertEqual(
            model.page.duplicateData,
            freed,
            "the freed space grew when a page was read"
        )
    }

    /// The order by name does not cut a group in half.
    ///
    /// The order by name is the order of the paths, and the paths of
    /// two groups can be interleaved. A group whose rows are split up is
    /// a group whose copies are lost.
    func testTheOrderByNameKeepsTheGroupsWhole() async {
        await await scanAndWait()

        // The order is set through the model, so that the results are
        // read again before the pages are walked. Setting the
        // preference alone reads the results again on a task of its
        // own, and the first page would then be in the old order while
        // the second is in the new one.
        await model.setGroupSort(.name)

        for group in model.page.groups {
            XCTAssertEqual(
                group.members.count,
                3,
                "group \(group.id) was cut in half by the order"
            )
        }

        // Every group is still there after the order.
        var seen: Set<UInt64> = []
        while true {
            let fresh = model.page.groups.dropFirst(seen.count)
            for group in fresh {
                XCTAssertTrue(seen.insert(group.id).inserted)
            }
            guard model.hasMoreGroups else { break }
            await model.loadMore()
        }
        XCTAssertEqual(seen.count, groupCount)
    }

    /// A folder shows only the groups that are in it.
    ///
    /// The filter is in the core, so that a page holds the groups that
    /// are in the folder and not the groups that are somewhere else.
    func testAFolderShowsOnlyTheGroupsThatAreInIt() async {
        // A second folder with its own groups.
        let other = workDirectory.deletingLastPathComponent()
            .appendingPathComponent("other", isDirectory: true)
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        for group in 0..<5 {
            let content = "the content of the other group \(group)\n"
            for copy in 0..<3 {
                let url = other.appendingPathComponent(
                    "other\(group)-copy\(copy).txt",
                    isDirectory: false
                )
                try? content.write(to: url, atomically: true, encoding: .utf8)
            }
        }

        // Scan both folders.
        model.selectedFolders = [workDirectory, other]
        await model.startScan()
        let deadline = Date().addingTimeInterval(60)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertFalse(model.isScanning)

        XCTAssertEqual(model.page.total, UInt64(groupCount + 5))

        // The location of one folder.
        model.currentLocation = .folder(workDirectory)
        await model.reloadResults()

        XCTAssertEqual(
            model.page.total,
            UInt64(groupCount),
            "the folder shows the groups of the other folder"
        )

        for group in model.page.groups {
            for member in group.members {
                XCTAssertTrue(
                    member.path.hasPrefix(workDirectory.path),
                    "\(member.path) is not in the folder"
                )
            }
        }
    }
}
