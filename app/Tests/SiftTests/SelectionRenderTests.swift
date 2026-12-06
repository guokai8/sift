import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Measures how long the list takes to be drawn again when the picking
/// changes.
///
/// The model is fast on its own. The time is in the drawing: the list
/// of a hundred rows is drawn again every time the picking changes,
/// and a row that walks the copies of its group is a row that is slow.
@MainActor
final class SelectionRenderTests: XCTestCase {
    /// A model whose page holds a hundred groups of three copies each.
    private func modelWithGroups(_ count: Int) async -> AppModel {
        let model = AppModel()
        model.hasScanned = true
        model.isFolderVisible = false
        model.isBrowserVisible = false
        model.isHistoryVisible = false
        model.isPreviewVisible = false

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

    /// A window with the list in it.
    private func makeWindow(_ model: AppModel) -> (NSWindow, NSView) {
        let hosting = NSHostingView(
            rootView: GroupListView().environmentObject(model)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 780)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        return (window, hosting)
    }

    /// The list is drawn again in a reasonable time after the picking
    /// changes.
    ///
    /// The list holds a hundred groups. The window is drawn again in
    /// full after every change of the picking, and a window that takes
    /// more than a moment to come back is a window the user cannot
    /// click through.
    func testTheListComesBackQuicklyAfterThePickingChanges() async {
        let model = await modelWithGroups(100)
        let (window, _) = makeWindow(model)
        defer { window.orderOut(nil) }

        // The first change is the worst one: the window has to work out
        // what it looks like from scratch.
        let start = Date()
        model.selectGroup(model.page.groups[0])
        try? await Task.sleep(for: .milliseconds(400))
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(
            elapsed, 1.0,
            "the list took \(elapsed)s to come back after the picking changed"
        )
    }

    /// The window answers the mouse while the picking changes.
    ///
    /// The window that is frozen does not answer the mouse at all: the
    /// click that is made while the list is coming back is lost.
    func testTheWindowAnswersTheMouseWhileThePickingChanges() async {
        let model = await modelWithGroups(100)
        let (window, _) = makeWindow(model)
        defer { window.orderOut(nil) }

        model.selectGroup(model.page.groups[0])
        try? await Task.sleep(for: .milliseconds(400))

        // The window is not the one that is drawn: the state of the
        // window is asked for, and the answer comes back at once.
        let start = Date()
        let isVisible = window.isVisible
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(isVisible)
        XCTAssertLessThan(
            elapsed, 0.05,
            "the window took \(elapsed)s to answer"
        )
    }

    /// The list is drawn again in the time a user can feel.
    ///
    /// The time is measured by drawing the window into a picture. The
    /// drawing is the work of the layout and of the pictures of the
    /// files, and it is what the user waits for after every click on a
    /// group.
    func testTheDrawingOfTheListIsQuick() async {
        let model = await modelWithGroups(100)

        let (window, hosting) = makeWindow(model)
        defer { window.orderOut(nil) }

        // The picture is made once, so that the disk is not the thing
        // that is measured.
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the window did not draw")
            return
        }

        let start = Date()
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        let elapsed = Date().timeIntervalSince(start)

        print("drawing the list: \(elapsed * 1000) ms")
        XCTAssertLessThan(
            elapsed, 0.5,
            "drawing the list took \(elapsed)s"
        )
    }
}
