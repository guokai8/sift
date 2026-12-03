import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests that the scheduled scan is set up as it should be.
@MainActor
final class ScheduleTests: XCTestCase {
    /// The model under test.
    private var model: AppModel!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-schedule-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        model = AppModel()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workDirectory.deletingLastPathComponent())
        model = nil
        try await super.tearDown()
    }

    /// The state of the schedule is read back from the core.
    ///
    /// The agent is not installed: the test only asks what the core
    /// thinks about it, so that no background item is left on the
    /// machine that ran the test.
    func testTheScheduleStateIsRead() async {
        await model.reloadScheduleStatus()

        XCTAssertFalse(model.isScheduledScanOn, "an agent was there that should not be")
        XCTAssertNil(model.scheduleMessage, "a message was given without a change")
    }

    /// The schedule can be turned on and off.
    ///
    /// The agent is only written when the command-line program is on the
    /// machine, and the test does not care: what is checked is that the
    /// model reports what the core said, and does not leave the app in a
    /// state that says otherwise.
    func testTheScheduleIsTurnedOnAndOff() async {
        model.selectedFolders = [workDirectory]
        model.scheduleInterval = .daily
        model.scheduleHour = 4

        await model.setScheduledScan(true)

        // The core says whether the agent could be written, and the model
        // says the same thing. The two must not disagree.
        if model.isScheduledScanOn {
            XCTAssertNotNil(model.scheduleMessage, "the agent was on without a word about it")

            await model.setScheduledScan(false)
            XCTAssertFalse(model.isScheduledScanOn, "the agent was not turned off")
            XCTAssertNotNil(model.scheduleMessage, "the agent was off without a word about it")
        } else {
            XCTAssertNotNil(
                model.scheduleMessage,
                "the agent was not turned on and nothing was said about it"
            )
        }
    }

    /// The day of the week is counted the way launchd counts it.
    func testTheWeekdayIsCountedTheWayLaunchdCountsIt() {
        model.scheduleWeekday = 3

        XCTAssertEqual(ScheduleInterval.weekdayNames.count, 7)
        XCTAssertEqual(ScheduleInterval.weekdayNames[0], "Sunday")
        XCTAssertEqual(ScheduleInterval.weekdayNames[6], "Saturday")
        XCTAssertEqual(model.scheduleWeekday, 3)
    }

    /// The settings of the schedule draw.
    func testTheScheduleSettingsAreDrawn() throws {
        let hosting = NSHostingView(
            rootView: ScheduleSettings().environmentObject(model)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        hosting.appearance = NSAppearance(named: .darkAqua)

        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)

        hosting.layoutSubtreeIfNeeded()
        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            XCTFail("the settings did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        XCTAssertGreaterThan(representation.pixelsWide, 300)

        window.orderOut(nil)
    }
}
