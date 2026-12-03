import XCTest
import SwiftUI
import AppKit
import QuickLookUI
@testable import Sift

/// Tests for the Quick Look panel.
///
/// The panel is the system's own. The tests check that the panel is
/// told what to show, and that the files of the focused group are the
/// files that are given to it.
@MainActor
final class QuickLookTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-quicklook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        let same = "the same content, over and over\n"
        try same.write(
            to: workDirectory.appendingPathComponent("one.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("two.txt"),
            atomically: true, encoding: .utf8
        )

        model = AppModel()
        model.selectedFolders = [workDirectory]
        await model.startScan()

        let deadline = Date().addingTimeInterval(60)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    override func tearDown() async throws {
        model.quickLook.close()
        model = nil
        try await super.tearDown()
    }

    /// The panel shows the copies of the group that is focused.
    ///
    /// The space bar shows the group that is focused when nothing is
    /// picked, so that the user can look at a group without picking
    /// anything first.
    func testTheFocusedGroupIsShown() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id

        let paths = model.quickLookPaths

        XCTAssertEqual(paths.count, group.members.count)
        XCTAssertEqual(Set(paths), Set(group.members.map(\.path)))
    }

    /// The picked files are shown when there are any.
    func testThePickedFilesAreShown() {
        guard let group = model.page.groups.first,
              let member = group.members.first,
              let other = group.members.last else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id
        model.toggleSelection(other)
        model.toggleSelection(member)

        // The keeper is picked as well, so that the user can look at
        // the picked files and not at the whole group.
        model.toggleSelection(member)

        XCTAssertEqual(model.quickLookPaths, [other.path])
    }

    /// The panel is opened on the files and it comes to the front.
    ///
    /// The panel is the system's own, so the test checks the state of
    /// the panel and not the picture of it.
    func testThePanelIsOpenedOnTheFiles() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id

        let urls = model.quickLookPaths.map { URL(fileURLWithPath: $0) }
        model.quickLook.toggle(urls)

        XCTAssertTrue(model.quickLook.isOpen)
        XCTAssertEqual(model.quickLook.items.count, urls.count)

        // The panel is the system's own, and it says how many files it
        // shows through its data source.
        let panel = QLPreviewPanel.shared()
        XCTAssertNotNil(panel?.dataSource)
        XCTAssertEqual(panel?.dataSource?.numberOfPreviewItems(in: panel!) , urls.count)

        model.quickLook.close()
        XCTAssertFalse(model.quickLook.isOpen)
    }

    /// The panel is closed when it is asked for a second time.
    func testThePanelIsClosedWhenItIsAskedForAgain() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id

        let urls = model.quickLookPaths.map { URL(fileURLWithPath: $0) }
        model.quickLook.toggle(urls)
        XCTAssertTrue(model.quickLook.isOpen)

        model.quickLook.toggle(urls)
        XCTAssertFalse(model.quickLook.isOpen)
    }

    /// The group is found even when it is not on the page.
    ///
    /// The page holds the groups of the first page only. A group that
    /// the user scrolled to and picked is a group that is not on the
    /// page any more, and the space bar still has to show it.
    func testAGroupThatIsNotOnThePageIsStillShown() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id

        // The group is taken out of the page, the way a group of the
        // second page is not on the first one.
        model.page.groups = []

        let paths = model.quickLookPaths

        XCTAssertEqual(paths.count, group.members.count)
        XCTAssertEqual(Set(paths), Set(group.members.map(\.path)))
    }

    /// The panel shows the files after the window in front has changed.
    ///
    /// The system takes the panel back from the app when the window in
    /// front changes, and the data source is set again when the panel
    /// is opened, so that the panel shows the files and not nothing.
    func testThePanelHasTheFilesAfterItIsOpenedAgain() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        model.focusedGroup = group.id

        let urls = model.quickLookPaths.map { URL(fileURLWithPath: $0) }
        model.quickLook.toggle(urls)
        model.quickLook.close()

        model.quickLook.toggle(urls)

        let panel = QLPreviewPanel.shared()
        XCTAssertNotNil(panel?.dataSource)
        XCTAssertEqual(panel?.dataSource?.numberOfPreviewItems(in: panel!), urls.count)
    }

    /// The panel is a child of the app's window.
    ///
    /// A panel without a parent does not come to the front, and the
    /// user sees nothing when the space bar is pressed.
    func testThePanelIsAChildOfTheWindow() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        // The window of the app is made here, because the tests do not
        // open the window of the app on their own.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sift"
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        model.focusedGroup = group.id

        let urls = model.quickLookPaths.map { URL(fileURLWithPath: $0) }
        model.quickLook.toggle(urls)

        let panel = QLPreviewPanel.shared()
        XCTAssertNotNil(panel?.parent, "the panel has no window to belong to")
        XCTAssertEqual(panel?.parent, window, "the panel belongs to the wrong window")
    }

    /// Nothing is shown when there is nothing to show.
    func testNothingIsShownWhenThereIsNothing() {
        model.focusedGroup = nil
        model.selectedPaths = []

        XCTAssertTrue(model.quickLookPaths.isEmpty)

        model.toggleQuickLook()
        XCTAssertFalse(model.quickLook.isOpen)
    }

    /// The panel is not a dot on the screen.
    ///
    /// The panel was collapsed to a small square when the app told the
    /// system where the panel was anchored. The panel is not anchored
    /// to anything, and the app says nothing about it, so that the
    /// panel takes the size it wants.
    func testThePanelIsNotCollapsed() {
        guard let group = model.page.groups.first else {
            XCTFail("no group was found")
            return
        }

        // The window of the app is made here, because the tests do not
        // open the window of the app on their own.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Sift"
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        model.focusedGroup = group.id

        let urls = model.quickLookPaths.map { URL(fileURLWithPath: $0) }
        model.quickLook.toggle(urls)

        let panel = QLPreviewPanel.shared()
        guard let panel else {
            XCTFail("the panel is not there")
            return
        }

        let size = panel.frame.size

        XCTAssertGreaterThan(size.width, 200, "the panel is too narrow")
        XCTAssertGreaterThan(size.height, 150, "the panel is too short")
    }
}
