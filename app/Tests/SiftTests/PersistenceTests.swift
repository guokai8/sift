import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests for the things the app remembers between runs.
///
/// The size of the window and the panels that are open are the shape of
/// the window the user left behind. A window that opens in a shape the
/// user did not choose is a window that has to be put right every time
/// it is opened.
@MainActor
final class PersistenceTests: XCTestCase {
    /// The keys the app writes its own settings under.
    ///
    /// The tests use their own keys and not the keys of the app, so
    /// that a test does not change the settings of the app that is
    /// being used.
    override func setUp() async throws {
        try await super.setUp()

        UserDefaults.standard.removeObject(forKey: PreferenceKey.windowWidth)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.windowHeight)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showSidebarPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showInspectorPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showHistoryPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showBrowserPanel)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: PreferenceKey.windowWidth)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.windowHeight)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showSidebarPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showInspectorPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showHistoryPanel)
        UserDefaults.standard.removeObject(forKey: PreferenceKey.showBrowserPanel)
        try await super.tearDown()
    }

    /// The panels are shown the way they were left.
    ///
    /// A key that was never written down is not read: an unset key
    /// reads as zero, and zero is not what the panels were.
    func testThePanelsAreShownTheWayTheyWereLeft() {
        UserDefaults.standard.set(false, forKey: PreferenceKey.showSidebarPanel)
        UserDefaults.standard.set(false, forKey: PreferenceKey.showInspectorPanel)
        UserDefaults.standard.set(true, forKey: PreferenceKey.showHistoryPanel)

        let model = AppModel()

        XCTAssertFalse(model.isFolderVisible)
        XCTAssertFalse(model.isPreviewVisible)
        XCTAssertTrue(model.isHistoryVisible)
    }

    /// A key that was never written down leaves the panels as they are.
    func testAPanelThatWasNeverChosenKeepsItsDefault() {
        let model = AppModel()

        XCTAssertTrue(model.isFolderVisible)
        XCTAssertTrue(model.isPreviewVisible)
        XCTAssertFalse(model.isHistoryVisible)
    }

    /// Closing a panel is remembered.
    func testClosingAPanelIsRemembered() {
        let model = AppModel()

        model.isFolderVisible = false
        model.isPreviewVisible = false
        model.isHistoryVisible = true

        let next = AppModel()

        XCTAssertFalse(next.isFolderVisible)
        XCTAssertFalse(next.isPreviewVisible)
        XCTAssertTrue(next.isHistoryVisible)
    }

    /// The size of the window is kept, and it is made to fit the
    /// screen.
    ///
    /// A window that was made wide on a big screen hangs over the edge
    /// of a small one. The size the user chose is kept, and it is
    /// shrunk when the screen is too small for it.
    func testTheWindowSizeIsKeptAndMadeToFit() {
        // The size the user chose.
        UserDefaults.standard.set(1100, forKey: PreferenceKey.windowWidth)
        UserDefaults.standard.set(700, forKey: PreferenceKey.windowHeight)

        // A small screen.
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)

        let size = AppDelegate.windowSize(for: small)

        XCTAssertEqual(size.width, 800 - 48, "the window hangs over the edge of the screen")
        XCTAssertEqual(size.height, 600 - 48, "the window hangs over the edge of the screen")
    }

    /// The size of the window is the size the user chose, when the
    /// screen is big enough for it.
    func testTheWindowSizeIsTheChosenOneOnABigScreen() {
        UserDefaults.standard.set(1100, forKey: PreferenceKey.windowWidth)
        UserDefaults.standard.set(700, forKey: PreferenceKey.windowHeight)

        let big = CGRect(x: 0, y: 0, width: 2560, height: 1440)

        let size = AppDelegate.windowSize(for: big)

        XCTAssertEqual(size.width, 1100)
        XCTAssertEqual(size.height, 700)
    }

    /// A window that was never sized opens at a share of the screen.
    func testAWindowThatWasNeverSizedOpensAtAShareOfTheScreen() {
        let big = CGRect(x: 0, y: 0, width: 2560, height: 1440)

        let size = AppDelegate.windowSize(for: big)

        XCTAssertEqual(size.width, AppDelegate.defaultWindowWidth)
        XCTAssertEqual(size.height, AppDelegate.defaultWindowHeight)
    }

    /// A window that is resized is written down.
    ///
    /// The size the user gives the window has to be kept, or the
    /// window opens at a size nobody chose. The window is resized here
    /// the way the system does it, and the size is written down.
    func testTheSizeOfAResizedWindowIsWrittenDown() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )

        let delegate = AppDelegate()
        delegate.watchWindowSizeForTesting(window)

        window.setContentSize(NSSize(width: 1000, height: 700))

        // The size is written down a moment after the window has come
        // to rest.
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if UserDefaults.standard.double(forKey: PreferenceKey.windowWidth) > 0 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        // The frame of the window is written down, and the frame is
        // the content and the title bar together.
        XCTAssertEqual(UserDefaults.standard.double(forKey: PreferenceKey.windowWidth), window.frame.width)
        XCTAssertEqual(UserDefaults.standard.double(forKey: PreferenceKey.windowHeight), window.frame.height)
    }

    /// The size the user chose is kept, even on a small screen.
    ///
    /// A window that was made to fit a small screen must not push that
    /// smaller size into the place where the user's own size is kept:
    /// the user's size is used again the next time the app is opened
    /// on a screen that can hold it.
    func testTheChosenSizeSurvivesASmallScreen() {
        AppDelegate.rememberWindowSize(CGSize(width: 1400, height: 900))

        let small = CGRect(x: 0, y: 0, width: 800, height: 600)

        // The window opens smaller than the user wanted, because the
        // screen is small.
        let opened = AppDelegate.windowSize(for: small)
        XCTAssertEqual(opened.width, 800 - 48)

        // The size the user chose is still there.
        let chosen = AppDelegate.chosenWindowSize(for: small)
        XCTAssertEqual(chosen.width, 1400)
        XCTAssertEqual(chosen.height, 900)
    }
}
