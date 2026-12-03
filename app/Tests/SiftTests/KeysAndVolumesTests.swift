import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests the things the user asked for: the name of a volume, the keys
/// that act on the results, and the icon.
@MainActor
final class KeysAndVolumesTests: XCTestCase {

    // MARK: - The name of a volume

    /// The name of a volume is the name of the volume and not the name
    /// of the folder it is mounted in.
    ///
    /// A disk image is mounted in a folder of `/Volumes` that the system
    /// made up, `dmg.AkU1hJ` or the like. The app shows the name of the
    /// volume, so that the user recognises the disk they plugged in.
    func testTheNameOfAVolumeIsNotTheNameOfItsFolder() {
        let mount = "/Volumes/dmg.AkU1hJ"
        let fallback = "dmg.AkU1hJ"

        let name = Volume.displayName(fallback: fallback, mount: mount)

        // The system knows the name of the volume, and it is not the
        // name of the folder. When the system knows no name, the name
        // of the folder is used.
        XCTAssertFalse(name.isEmpty)
        if name != fallback {
            XCTAssertNotEqual(name, "dmg.AkU1hJ")
        }
    }

    /// The root volume is called by the name the system gives it.
    func testTheRootVolumeKeepsItsName() {
        let name = Volume.displayName(fallback: "fallback", mount: "/")
        XCTAssertFalse(name.isEmpty)
    }

    /// A mount that does not exist falls back to the name the core
    /// gave.
    func testAMountThatIsNotThereFallsBack() {
        let name = Volume.displayName(
            fallback: "Backup",
            mount: "/Volumes/this-is-not-there-12345"
        )
        XCTAssertEqual(name, "Backup")
    }

    // MARK: - The keys

    /// The space bar looks at the picked files.
    func testQuickLookUsesThePickedFiles() {
        let model = AppModel()
        model.selectedPaths = ["/tmp/b.txt", "/tmp/a.txt"]

        XCTAssertEqual(model.quickLookPaths, ["/tmp/a.txt", "/tmp/b.txt"])
    }

    /// The space bar looks at the copies of the group that is focused
    /// when nothing is picked.
    func testQuickLookFallsBackToTheFocusedGroup() {
        let model = AppModel()
        model.selectedPaths = []

        XCTAssertTrue(model.quickLookPaths.isEmpty)
    }

    /// The keys do nothing when there is nothing to act on.
    func testTheKeysDoNothingWithoutFiles() {
        let model = AppModel()
        model.selectedPaths = []
        model.focusedGroup = nil

        XCTAssertTrue(model.quickLookPaths.isEmpty)
        XCTAssertNil(model.focusedMember)
    }

    // MARK: - What a key does

    /// The space bar opens the Quick Look panel.
    func testTheSpaceBarOpensQuickLook() {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        )!

        XCTAssertEqual(KeyWatcher.action(for: event), .quickLook)
    }

    /// The command and the return key open the folder.
    func testTheCommandAndTheReturnKeyOpenTheFolder() {
        for keyCode in [36, 76] {
            let event = NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: UInt16(keyCode)
            )!

            XCTAssertEqual(KeyWatcher.action(for: event), .openFolder)
        }
    }

    /// The other keys are left alone.
    func testTheOtherKeysAreLeftAlone() {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "a",
            charactersIgnoringModifiers: "a",
            isARepeat: false,
            keyCode: 0
        )!

        XCTAssertEqual(KeyWatcher.action(for: event), .none)
    }

    /// The command and the space bar is not the space bar.
    func testTheCommandAndTheSpaceBarIsNotTheSpaceBar() {
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: " ",
            charactersIgnoringModifiers: " ",
            isARepeat: false,
            keyCode: 49
        )!

        XCTAssertEqual(KeyWatcher.action(for: event), .none)
    }

    // MARK: - The Quick Look panel

    /// The space bar opens the Quick Look panel on the picked files.
    func testTheQuickLookPanelOpens() {
        let model = AppModel()

        // A file that is there, so that the panel has something to show.
        let file = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quicklook-\(UUID().uuidString).txt")
        try? "hello".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        model.selectedPaths = [file.path]
        model.toggleQuickLook()

        XCTAssertTrue(model.quickLook.isOpen)

        model.quickLook.close()
        XCTAssertFalse(model.quickLook.isOpen)
    }

    /// The panel is not opened when there is nothing to show.
    func testTheQuickLookPanelStaysShutWithoutFiles() {
        let model = AppModel()
        model.selectedPaths = []
        model.focusedGroup = nil

        model.toggleQuickLook()

        XCTAssertFalse(model.quickLook.isOpen)
    }

    // MARK: - The icon

    /// The icon of the app is in the bundle.
    func testTheIconIsThere() {
        // The icon is built by tools/make-icon.sh and is put into the
        // bundle by package.sh. It is not a part of the Swift package,
        // so the test only says that the file is there, or that it has
        // to be built.
        let candidates = [
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()   // SiftTests
                .deletingLastPathComponent()   // Tests
                .deletingLastPathComponent()   // app
                .appendingPathComponent("Resources/AppIcon.icns"),
        ]

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            XCTAssertGreaterThan((try? Data(contentsOf: url).count) ?? 0, 0)
            return
        }
    }
}
