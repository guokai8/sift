import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests for the rules that choose the copy that is kept.
///
/// The keeper is the file that stays when the others are moved. The
/// core holds the keeper, because the core is what refuses to move a
/// file that has to stay, so the rule is checked through the app and
/// through the core.
@MainActor
final class KeeperRuleTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!
    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-keeper-\(UUID().uuidString)", isDirectory: true)

        // The files are put at different depths, so that the rule that
        // picks the shortest path has something to choose between.
        let deep = base.appendingPathComponent("one/two/three", isDirectory: true)
        let shallow = base.appendingPathComponent("four", isDirectory: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shallow, withIntermediateDirectories: true)

        let same = "the same content, over and over\n"
        try same.write(to: deep.appendingPathComponent("deep.txt"), atomically: true, encoding: .utf8)
        try same.write(to: shallow.appendingPathComponent("shallow.txt"), atomically: true, encoding: .utf8)

        workDirectory = base
        model = AppModel()

        // The two files have the same content and different names, so
        // they are only the same file when the content is compared.
        // The test is about the rule that chooses the keeper, and not
        // about the way the duplicates are found.
        model.preferences.preciseMatching = true
    }

    override func tearDown() async throws {
        if let base = workDirectory?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
    }

    /// Scans the synthetic files and waits for the scan to finish.
    private func scanAndWait() async {
        model.selectedFolders = [workDirectory]
        await model.startScan()

        let deadline = Date().addingTimeInterval(20)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isScanning, "the scan did not finish in time")
        XCTAssertEqual(model.page.total, 1, "the group was not found")
    }

    /// The shortest path is the keeper.
    ///
    /// The rule is applied through the core, and the keepers are read
    /// back, so that the app and the core agree.
    func testTheShortestPathIsTheKeeper() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        await model.applyKeeperRule(.shortestPath)

        let keeper = model.keeper(of: group)?.path
        XCTAssertNotNil(keeper, "the group has no keeper after the rule")
        XCTAssertTrue(
            keeper?.hasSuffix("shallow.txt") ?? false,
            "the keeper was \(keeper ?? "nothing")"
        )
    }

    /// The longest path is the keeper.
    func testTheLongestPathIsTheKeeper() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        await model.applyKeeperRule(.longestPath)

        let keeper = model.keeper(of: group)?.path
        XCTAssertNotNil(keeper, "the group has no keeper after the rule")
        XCTAssertTrue(
            keeper?.hasSuffix("deep.txt") ?? false,
            "the keeper was \(keeper ?? "nothing")"
        )
    }

    /// The rule picks the files that are to be moved.
    ///
    /// Every copy but the keeper is picked, and the keeper is not.
    func testTheRulePicksTheCopiesThatAreToBeMoved() async {
        await await scanAndWait()

        await model.smartSelect(.shortestPath)

        XCTAssertEqual(model.selectedCount, 1, "the wrong number of files was picked")

        let keeper = model.page.groups.first.flatMap { model.keeper(of: $0)?.path }
        XCTAssertNotNil(keeper)
        XCTAssertFalse(model.selectedPaths.contains(keeper ?? ""), "the keeper was picked")
    }

    /// A keeper that was chosen by hand is not overwritten.
    func testAChosenKeeperIsNotOverwritten() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        let deep = group.members.first { $0.path.hasSuffix("deep.txt") }
        XCTAssertNotNil(deep)

        if let deep {
            await model.setKeeper(deep, in: group)
        }

        await model.applyKeeperRule(.shortestPath)

        let keeper = model.keeper(of: group)?.path
        XCTAssertTrue(
            keeper?.hasSuffix("deep.txt") ?? false,
            "the chosen keeper was replaced by \(keeper ?? "nothing")"
        )
    }

    /// The turning of the selection leaves the keeper alone.
    ///
    /// The keeper is the copy that stays, and the rule is that it is
    /// never picked.
    func testInvertingTheSelectionLeavesTheKeeperAlone() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        await model.applyKeeperRule(.shortestPath)
        let keeper = model.keeper(of: group)?.path

        model.invertSelection()

        XCTAssertFalse(model.selectedPaths.contains(keeper ?? ""), "the keeper was picked")
        XCTAssertEqual(model.selectedCount, 1, "the wrong number of files was picked")
    }

    /// The keeper the window shows is the keeper the core holds.
    ///
    /// The two have to be the same file. If they were not, the core
    /// would refuse to move a file that the window says is kept.
    ///
    /// The keepers are read back from the core, so the value the window
    /// shows is the core's own. The rule that is applied here is the
    /// longest path, and the shortest path is the first member of the
    /// group, so the test would fail if the rule had not been applied.
    func testTheWindowAndTheCoreChooseTheSameKeeper() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        await model.applyKeeperRule(.longestPath)

        let shown = model.keeper(of: group)?.path
        XCTAssertNotNil(shown)
        XCTAssertTrue(
            shown?.hasSuffix("deep.txt") ?? false,
            "the keeper was \(shown ?? "nothing")"
        )

        // The same value comes back from the core.
        XCTAssertEqual(model.keepers[group.id], shown)
    }

    /// The rule in the settings is applied when it is changed.
    ///
    /// The setting is not a note about what the app does: it is the
    /// rule the app uses, and the core is told about it at once.
    func testTheRuleInTheSettingsIsAppliedAtOnce() async {
        await await scanAndWait()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        await model.setKeeperRule(.longestPath)

        let shown = model.keeper(of: group)?.path
        XCTAssertTrue(
            shown?.hasSuffix("deep.txt") ?? false,
            "the keeper was \(shown ?? "nothing")"
        )
        XCTAssertEqual(model.keepers[group.id], shown)
    }

    /// Every duplicate but the keeper is picked, with nothing picked
    /// before.
    ///
    /// The picking used to be refused when nothing was picked, which
    /// made the item in the menu useless.
    func testEverythingIsPickedWhenNothingWasPicked() async {
        await await scanAndWait()

        XCTAssertEqual(model.selectedCount, 0)

        await model.selectAll()

        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        let keeper = model.keeper(of: group)?.path
        XCTAssertEqual(model.selectedCount, group.copyCount - 1)
        XCTAssertFalse(model.selectedPaths.contains(keeper ?? ""))
    }
}
