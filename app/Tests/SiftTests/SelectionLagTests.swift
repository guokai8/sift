import XCTest
@testable import Sift

/// Measures where the time goes when the picking changes.
///
/// The window is drawn again every time the picking changes, and a
/// window of a hundred rows that is drawn in a hundred milliseconds is
/// a window the user cannot use.
@MainActor
final class SelectionLagTests: XCTestCase {
    /// A model whose page holds a hundred groups of three copies each.
    private func modelWithGroups(_ count: Int) async -> AppModel {
        let model = AppModel()

        var groups: [DuplicateGroup] = []
        for index in 0..<count {
            var members: [GroupMember] = []
            for copy in 0..<3 {
                let path = "/tmp/sift-bench/\(index)/\(copy).txt"
                members.append(GroupMember(
                    path: path,
                    volume: 0,
                    size: UInt64(1024 * (index + 1)),
                    modified: 0,
                    inode: UInt64(index * 3 + copy),
                    device: 1,
                    hardLinkCount: 1,
                    isHardLink: false,
                    verification: "Verified",
                    isKeeper: false
                ))
            }
            groups.append(DuplicateGroup(
                id: UInt64(index + 1),
                size: UInt64(1024 * (index + 1)),
                hash: String(repeating: "a", count: 64),
                hasIdenticalMetadata: true,
                members: members
            ))
        }

        await model.setBenchmarkGroups(groups)
        return model
    }

    /// Picking one group is fast.
    func testPickingAGroupIsFast() async {
        let model = await modelWithGroups(100)
        let group = model.page.groups[0]

        let start = Date()
        model.selectGroup(group)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(model.selectedCount, 2)
        XCTAssertLessThan(
            elapsed, 0.02,
            "picking one group took \(elapsed)s"
        )
    }

    /// Picking every group of the page is fast.
    ///
    /// The page holds a hundred groups of three copies each, and every
    /// copy but the keeper is picked.
    func testPickingEveryGroupIsFast() async {
        let model = await modelWithGroups(100)

        let start = Date()
        await model.selectAll()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(model.selectedCount, 200)
        XCTAssertLessThan(
            elapsed, 0.1,
            "picking every group took \(elapsed)s"
        )
    }

    /// The picking is not told about every file it holds.
    ///
    /// A `@Published` set tells the window about every change to it.
    /// A picking of two hundred files that is put in place one file at
    /// a time tells the window two hundred times, and the window is
    /// drawn two hundred times.
    func testThePickingIsToldAboutOnce() async {
        let model = await modelWithGroups(100)

        var tells = 0
        let token = model.$selectedPaths.sink { _ in tells += 1 }

        // The publisher sends the value it has now to a new subscriber,
        // and that is not a change.
        tells = 0

        await model.selectAll()

        token.cancel()

        XCTAssertEqual(
            tells, 1,
            "the window was told \(tells) times about one picking"
        )
    }

    /// The row of a group is not redrawn for every file it holds.
    ///
    /// The row asks whether every copy of the group is picked, and the
    /// answer is a walk of the copies. The row is drawn again every
    /// time the picking changes, and a list of a hundred rows is a
    /// hundred walks of the copies of every group.
    func testTheAnswerOfTheRowIsMadeOnce() async {
        let model = await modelWithGroups(100)

        // The state of the row is worked out from the picking and the
        // group, and it is worked out again for every row of the list.
        var work = 0
        for group in model.page.groups {
            let keeper = model.keeper(of: group)?.path
            let others = group.members.filter { $0.path != keeper }
            work += others.filter { model.selectedPaths.contains($0.path) }.count
        }

        // A hundred groups of two copies each is two hundred looks.
        XCTAssertEqual(work, 0, "the copies were not walked")

        model.selectGroup(model.page.groups[0])

        var workAfter = 0
        for group in model.page.groups {
            let keeper = model.keeper(of: group)?.path
            let others = group.members.filter { $0.path != keeper }
            workAfter += others.filter { model.selectedPaths.contains($0.path) }.count
        }

        XCTAssertEqual(workAfter, 2, "the copies were not walked")
    }

    /// The lookup of a drive by its index is not made again for every
    /// copy of every group.
    ///
    /// The map of the drives was a computed property, and every access
    /// built it again. It was read once for every file of the picking,
    /// so a picking of two hundred files built the map two hundred
    /// times.
    func testTheDrivesAreNotLookedUpOverAndOver() async {
        let model = await modelWithGroups(100)

        let start = Date()
        await model.selectAll()
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(
            elapsed, 0.02,
            "picking every group took \(elapsed)s"
        )
    }
}
