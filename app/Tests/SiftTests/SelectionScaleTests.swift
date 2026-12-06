import XCTest
import Foundation
@testable import Sift

/// Measures the click when a big picking is already there.
///
/// The picking of a hundred thousand files is a thing the user makes
/// once, with "Pick All". Every click after that is made on top of
/// it, and the click has to be quick.
@MainActor
final class SelectionScaleTests: XCTestCase {
    /// A model with a thousand groups of a hundred files each.
    ///
    /// The user has picked every file of every group, and the picking
    /// holds a hundred thousand paths.
    private func modelWithPicking(groupCount: Int, perGroup: Int) async -> AppModel {
        let model = AppModel()

        var groups: [DuplicateGroup] = []
        var paths: Set<String> = []

        for index in 0..<groupCount {
            var members: [GroupMember] = []
            for copy in 0..<perGroup {
                let path = "/tmp/sift-bench/\(index)/\(copy).txt"
                paths.insert(path)
                members.append(GroupMember(
                    path: path,
                    volume: 0,
                    size: 1024,
                    modified: 0,
                    inode: UInt64(index * perGroup + copy),
                    device: 1,
                    hardLinkCount: 1,
                    isHardLink: false,
                    verification: "Verified",
                    isKeeper: false
                ))
            }
            groups.append(DuplicateGroup(
                id: UInt64(index + 1),
                size: 1024,
                hash: String(repeating: "a", count: 64),
                hasIdenticalMetadata: true,
                members: members
            ))
        }

        await model.setBenchmarkGroups(groups)

        // The user has picked everything.
        model.selectedPaths = paths
        XCTAssertEqual(model.selectedCount, groupCount * perGroup)

        return model
    }

    /// The click on one file is quick even with a big picking there.
    ///
    /// The picking is copied and put back, and the size of the picking
    /// is worked out. The size is a sum, and a sum is not walked every
    /// time one of its terms changes.
    func testTheClickOnOneFileIsQuickWithABigPickingThere() async {
        let model = await modelWithPicking(groupCount: 1_000, perGroup: 100)

        let member = model.page.groups[0].members[0]

        let start = Date()
        model.toggleSelection(member)
        let elapsed = Date().timeIntervalSince(start)

        print("click on one file with 100k picked: \(elapsed * 1000) ms")
        XCTAssertLessThan(
            elapsed, 0.02,
            "a click on one file with a picking of a hundred thousand files took \(elapsed)s"
        )
    }

    /// The size of the picking is not worked out from the whole of it on
    /// every click.
    func testTheSizeIsRightAfterEveryClick() async {
        let model = await modelWithPicking(groupCount: 10, perGroup: 100)

        // Every file is 1024 bytes.
        XCTAssertEqual(model.selectedSize, 1_024 * 1_000)

        let member = model.page.groups[0].members[0]
        model.toggleSelection(member)

        XCTAssertEqual(model.selectedSize, 1_024 * 999)

        model.toggleSelection(member)

        XCTAssertEqual(model.selectedSize, 1_024 * 1_000)
    }

    /// The size of the picking is right after a group is picked and
    /// after it is unpicked.
    func testTheSizeIsRightAfterAGroupIsPicked() async {
        let model = await modelWithPicking(groupCount: 10, perGroup: 100)

        let group = model.page.groups[0]
        model.deselectGroup(group)

        // Every file of the group is unpicked, keeper and all.
        XCTAssertEqual(model.selectedSize, 1_024 * 900)

        model.selectGroup(group)

        // The keeper is not picked, so the group of a hundred files
        // gives ninety-nine back.
        XCTAssertEqual(model.selectedSize, 1_024 * 999)
    }

    /// The size of the picking is right after everything is unpicked.
    func testTheSizeIsRightAfterEverythingIsUnpicked() async {
        let model = await modelWithPicking(groupCount: 10, perGroup: 100)

        model.deselectAll()

        XCTAssertEqual(model.selectedSize, 0)
        XCTAssertEqual(model.selectedCount, 0)
    }
}
