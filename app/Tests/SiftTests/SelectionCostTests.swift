import XCTest
import Foundation
@testable import Sift

/// Measures the pieces of the work that happens when the picking
/// changes.
///
/// The model is fast on its own with a small picking. The lag shows
/// with a big one, and the pieces below are the ones that grow with
/// the size of the picking.
@MainActor
final class SelectionCostTests: XCTestCase {
    /// How long it takes to copy and put back a set of a hundred
    /// thousand paths.
    ///
    /// Every picking function copies the whole set and puts it back,
    /// because a `@Published` set that is changed one file at a time
    /// tells the window about every file.
    func testTheCopyOfThePickingIsPaidEveryTime() {
        var paths = Set<String>()
        for index in 0..<100_000 {
            paths.insert("/tmp/sift-bench/\(index)/copy.txt")
        }

        let start = Date()
        for _ in 0..<10 {
            var picked = paths
            picked.insert("/tmp/sift-bench/new/copy.txt")
            paths = picked
        }
        let elapsed = Date().timeIntervalSince(start)

        let each = elapsed / 10
        print("copy of 100k paths: \(each * 1000) ms")
        XCTAssertLessThan(
            each, 0.05,
            "copying a picking of a hundred thousand paths took \(each)s"
        )
    }

    /// How long it takes to say a size.
    ///
    /// Every row of the list says the size of its group twice, and the
    /// list is drawn again every time the picking changes.
    func testSayingASizeIsNotSlow() {
        let start = Date()
        var total = 0
        for index in 0..<200 {
            total += SizeText.string(fromByteCount: Int64(index * 1024)).count
        }
        let elapsed = Date().timeIntervalSince(start)

        print("200 sizes: \(elapsed * 1000) ms")
        XCTAssertGreaterThan(total, 0)
        XCTAssertLessThan(
            elapsed, 0.05,
            "saying 200 sizes took \(elapsed)s"
        )
    }

    /// How long it takes to walk the picking and work out its size.
    ///
    /// The walk happens every time the picking changes, and it is done
    /// for every file of the picking.
    func testTheWalkOfThePickingIsNotSlow() async {
        let model = AppModel()

        var paths: Set<String> = []
        var members: [GroupMember] = []
        for index in 0..<50_000 {
            let path = "/tmp/sift-bench/\(index)/copy.txt"
            paths.insert(path)
            members.append(GroupMember(
                path: path,
                volume: 0,
                size: 1024,
                modified: 0,
                inode: UInt64(index),
                device: 1,
                hardLinkCount: 1,
                isHardLink: false,
                verification: "Verified",
                isKeeper: false
            ))
        }

        // The registry is what the walk reads.
        await model.setBenchmarkGroups([
            DuplicateGroup(
                id: 1,
                size: 1024,
                hash: String(repeating: "a", count: 64),
                hasIdenticalMetadata: true,
                members: members
            )
        ])

        let start = Date()
        model.selectedPaths = paths
        let elapsed = Date().timeIntervalSince(start)

        print("walk of 50k paths: \(elapsed * 1000) ms")
        XCTAssertLessThan(
            elapsed, 0.05,
            "walking a picking of fifty thousand paths took \(elapsed)s"
        )
    }
}
