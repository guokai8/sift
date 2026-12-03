import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests for the widths of the panels of the window.
///
/// The user drags the divider between two panels, and the width of the
/// panel that is left of it is written down. The window is opened again
/// with the panels as wide as the user left them.
@MainActor
final class PanelWidthTests: XCTestCase {
    /// The keys the widths are kept under.
    private var keys: [String] {
        WindowPanel.allCases.map(\.preferenceKey)
    }

    /// The state of the probe.
    final class Box: ObservableObject {
        @Published var showSidebar = true
        @Published var showBrowser = false
    }

    /// The view under test.
    struct Probe: View {
        @ObservedObject var box: Box
        @ObservedObject var widths: PanelWidths

        var body: some View {
            HSplitView {
                if box.showSidebar {
                    Color.red
                        .frame(
                            minWidth: WindowPanel.sidebar.minimumWidth,
                            maxWidth: .infinity
                        )
                }
                if box.showBrowser {
                    Color.green
                        .frame(
                            minWidth: WindowPanel.browser.minimumWidth,
                            maxWidth: .infinity
                        )
                }
                Color.blue
                    .frame(
                        minWidth: WindowPanel.results.minimumWidth,
                        maxWidth: .infinity
                    )
            }
            .overlay(
                SplitWidthObserver(
                    panels: visiblePanels,
                    widths: widths
                )
            )
        }

        /// The panels that are shown.
        var visiblePanels: [WindowPanel] {
            var panels: [WindowPanel] = []
            if box.showSidebar { panels.append(.sidebar) }
            if box.showBrowser { panels.append(.browser) }
            panels.append(.results)
            return panels
        }
    }

    /// Clears the widths that were written down.
    override func setUp() async throws {
        try await super.setUp()
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    override func tearDown() async throws {
        for key in keys {
            UserDefaults.standard.removeObject(forKey: key)
        }
        try await super.tearDown()
    }

    /// The width of a panel is written down when it changes.
    func testAWidthIsWrittenDown() {
        let widths = PanelWidths()
        XCTAssertEqual(widths.width(of: .sidebar), WindowPanel.sidebar.defaultWidth)

        widths.setWidth(333, of: .sidebar)

        XCTAssertEqual(widths.width(of: .sidebar), 333)
        XCTAssertEqual(UserDefaults.standard.double(forKey: WindowPanel.sidebar.preferenceKey), 333)
    }

    /// A width that is below the smallest is not taken.
    func testAWidthBelowTheSmallestIsNotTaken() {
        let widths = PanelWidths()

        widths.setWidth(10, of: .sidebar)

        XCTAssertEqual(widths.width(of: .sidebar), WindowPanel.sidebar.minimumWidth)
    }

    /// The width that was written down is read back.
    func testAWrittenWidthIsReadBack() {
        UserDefaults.standard.set(400, forKey: WindowPanel.sidebar.preferenceKey)

        let widths = PanelWidths()

        XCTAssertEqual(widths.width(of: .sidebar), 400)
    }

    /// A panel that has no width written down has its default.
    func testAPanelWithoutAWidthHasItsDefault() {
        let widths = PanelWidths()

        XCTAssertEqual(widths.width(of: .browser), WindowPanel.browser.defaultWidth)
        XCTAssertEqual(widths.width(of: .results), WindowPanel.results.defaultWidth)
    }

    /// The widths are put back when the window is opened again.
    ///
    /// The window is opened, the divider is dragged, the window is
    /// closed, and the window is opened again. The panels are as wide
    /// as they were left.
    func testTheWidthsArePutBack() throws {
        let box = Box()
        let widths = PanelWidths()

        // The first window.
        let (hosting, window) = makeWindow(box, widths)
        guard let split = findSplit(hosting) else {
            XCTFail("the split view was not found")
            return
        }

        // The user drags the divider.
        setWidths(split, [420, 380])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        // The width was written down.
        XCTAssertEqual(
            UserDefaults.standard.double(forKey: WindowPanel.sidebar.preferenceKey),
            420,
            accuracy: 2
        )

        window.orderOut(nil)

        // The second window.
        let (second, _) = makeWindow(box, widths)
        guard let secondSplit = findSplit(second) else {
            XCTFail("the split view was not found")
            return
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.8))

        let panels = secondSplit.arrangedSubviews
        XCTAssertEqual(panels.count, 2)
        XCTAssertEqual(panels[0].frame.width, 420, accuracy: 3)
    }

    /// The widths are put back when a panel is shown again.
    ///
    /// The user hides the browser, the window is opened again, and the
    /// browser is shown. The browser is as wide as it was left.
    func testTheWidthsSurviveAHiddenPanel() throws {
        let box = Box()
        let widths = PanelWidths()

        // The first window: the browser is shown.
        let (hosting, window) = makeWindow(box, widths)
        guard let split = findSplit(hosting) else {
            XCTFail("the split view was not found")
            return
        }

        setWidths(split, [420, 380])
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        XCTAssertEqual(
            UserDefaults.standard.double(forKey: WindowPanel.sidebar.preferenceKey),
            420,
            accuracy: 2
        )

        window.orderOut(nil)

        // The second window: the browser is hidden from the start.
        box.showBrowser = false
        let (second, _) = makeWindow(box, widths)
        guard let secondSplit = findSplit(second) else {
            XCTFail("the split view was not found")
            return
        }

        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        XCTAssertEqual(secondSplit.arrangedSubviews.count, 2)

        // The browser is shown again.
        box.showBrowser = true
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        second.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))

        XCTAssertEqual(secondSplit.arrangedSubviews.count, 3)
        XCTAssertEqual(
            secondSplit.arrangedSubviews[0].frame.width,
            420,
            accuracy: 3
        )
    }

    /// The real window keeps the width of the sidebar.
    ///
    /// The window that the app shows is used and not a stand-in, so
    /// that the way the observer is put in is checked as well.
    func testTheRealWindowKeepsTheWidthOfTheSidebar() throws {
        let model = AppModel()
        model.hasScanned = true
        model.isFolderVisible = true
        model.isBrowserVisible = false
        model.isHistoryVisible = false
        model.isPreviewVisible = false

        let hosting = NSHostingView(rootView: ContentView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 780)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))

        guard let split = findSplit(hosting) else {
            XCTFail("the split view was not found")
            return
        }

        // The user drags the divider.
        setWidths(split, [460])
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))

        XCTAssertEqual(
            UserDefaults.standard.double(forKey: WindowPanel.sidebar.preferenceKey),
            460,
            accuracy: 3
        )

        window.orderOut(nil)
    }

    /// The real window opens with the width that was written down.
    ///
    /// The window that the app shows is used and not a stand-in, so
    /// that the way the observer is put in is checked as well.
    func testTheRealWindowOpensWithTheWidthThatWasWrittenDown() throws {
        UserDefaults.standard.set(500, forKey: WindowPanel.sidebar.preferenceKey)

        let model = AppModel()
        model.hasScanned = true
        model.isFolderVisible = true
        model.isBrowserVisible = false
        model.isHistoryVisible = false
        model.isPreviewVisible = false

        let hosting = NSHostingView(rootView: ContentView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 780)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        guard let split = findSplit(hosting) else {
            XCTFail("the split view was not found")
            return
        }

        XCTAssertEqual(
            split.arrangedSubviews[0].frame.width,
            500,
            accuracy: 3
        )

        window.orderOut(nil)
    }

    /// The observer does not take the mouse away from the panels.
    ///
    /// The observer lies over the split view, and a view that is there
    /// takes the mouse away from the panels underneath it: the list
    /// could not be scrolled and the rows could not be clicked.
    func testTheObserverDoesNotTakeTheMouse() throws {
        let box = Box()
        let widths = PanelWidths()

        let (hosting, window) = makeWindow(box, widths)
        defer { window.orderOut(nil) }

        guard let observer = findObserver(hosting) else {
            XCTFail("the observer was not found")
            return
        }

        // The observer is over the panels, so the mouse reaches the
        // panel underneath and not the observer.
        let point = NSPoint(x: 100, y: 100)
        XCTAssertNil(
            observer.hitTest(point),
            "the observer takes the mouse away from the panels"
        )

        // The mouse reaches the panel underneath.
        let hit = hosting.hitTest(point)
        XCTAssertNotNil(hit, "the mouse reaches nothing at all")
        XCTAssertFalse(
            hit === observer,
            "the mouse reaches the observer and not the panel"
        )
    }

    /// Finds the observer in a tree.
    private func findObserver(_ view: NSView) -> SplitWidthObserver.SplitWidthView? {
        if let found = view as? SplitWidthObserver.SplitWidthView { return found }
        for sub in view.subviews {
            if let found = findObserver(sub) { return found }
        }
        return nil
    }

    /// Makes a window with a probe in it.
    private func makeWindow(_ box: Box, _ widths: PanelWidths) -> (NSHostingView<Probe>, NSWindow) {
        let hosting = NSHostingView(rootView: Probe(box: box, widths: widths))
        hosting.frame = NSRect(x: 0, y: 0, width: 1400, height: 400)
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.0))
        return (hosting, window)
    }

    /// Finds the split view in a tree.
    private func findSplit(_ view: NSView) -> NSSplitView? {
        if let split = view as? NSSplitView { return split }
        for sub in view.subviews {
            if let found = findSplit(sub) { return found }
        }
        return nil
    }

    /// Moves the dividers to give the panels the widths that are asked
    /// for.
    private func setWidths(_ split: NSSplitView, _ targets: [Int]) {
        var position: CGFloat = 0

        // Every panel but the last one has a divider to its right.
        let dividers = min(targets.count, split.arrangedSubviews.count - 1)

        for index in 0..<dividers {
            position += CGFloat(targets[index])
            split.setPosition(position, ofDividerAt: index)
            position += split.dividerThickness
        }

        split.adjustSubviews()
    }
}
