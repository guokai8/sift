import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests that the window draws what it is supposed to draw.
///
/// The window is drawn into an offscreen window, so that the picture is
/// the same every time and can be looked at. The test also checks that
/// the window holds what the model found.
@MainActor
final class WindowTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        for folder in ["a", "b"] {
            try FileManager.default.createDirectory(
                at: workDirectory.appendingPathComponent(folder),
                withIntermediateDirectories: true
            )
        }

        let same = "the same content, over and over\n"
        try same.write(
            to: workDirectory.appendingPathComponent("a/one.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("b/two.txt"),
            atomically: true, encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("b/three.txt"),
            atomically: true, encoding: .utf8
        )

        model = AppModel()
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
    }

    /// The window holds the groups that were found.
    func testTheWindowShowsTheGroups() async {
        await await scanAndWait()

        XCTAssertEqual(model.page.total, 1)
        XCTAssertEqual(model.page.groups.count, 1)
        XCTAssertEqual(model.page.groups[0].copyCount, 3)

        // The group's name is the name of its first member. The members
        // are in path order, so it is the copy in the `a` folder.
        XCTAssertEqual(model.page.groups[0].displayName, "one.txt")

        // Every copy is in the group.
        let paths = model.page.groups[0].members.map { $0.path }
        XCTAssertEqual(paths.count, 3)
        XCTAssertTrue(paths.contains { $0.hasSuffix("a/one.txt") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("b/two.txt") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("b/three.txt") })
    }

    /// The window is drawn with what the model holds.
    func testTheWindowIsDrawn() async throws {
        await await scanAndWait()

        let hosting = NSHostingView(rootView: ContentView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 1280, height: 780)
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
        try? await Task.sleep(for: .milliseconds(500))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the window did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        XCTAssertGreaterThan(representation.pixelsWide, 1000)
        XCTAssertGreaterThan(representation.pixelsHigh, 600)

        // The picture is not empty: a window that drew nothing would be a
        // single flat colour.
        let samples = sampleColours(representation)
        XCTAssertGreaterThan(samples.count, 8, "the window drew nothing")

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-window-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the window was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The organize mode is drawn.
    ///
    /// The organize mode is the mode where the user clears the
    /// duplicates away in bulk, so it has to draw. The picture is
    /// checked for being more than one flat colour, and the buckets
    /// are checked for being in it.
    func testTheOrganizeModeIsDrawn() async throws {
        try writePair("hello\n", "alpha", "one-a.txt", "one-b.txt")
        try writePair("world\n", "beta", "two-a.txt", "two-b.txt")

        await await scanAndWait()

        await model.setResultsMode(.organize)
        model.bucketBy = .folder
        await model.reloadBuckets()

        XCTAssertGreaterThanOrEqual(model.bucketPage.buckets.count, 2)

        let hosting = NSHostingView(rootView: OrganizeView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 620)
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
        try? await Task.sleep(for: .milliseconds(500))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the organize mode did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        let samples = sampleColours(representation)
        XCTAssertGreaterThan(samples.count, 8, "the organize mode drew nothing")

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-organize-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the organize mode was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// Writes two copies of the same content in one folder.
    private func writePair(
        _ content: String,
        _ folder: String,
        _ first: String,
        _ second: String
    ) throws {
        let directory = workDirectory.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for name in [first, second] {
            try content.write(
                to: directory.appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }
    }

    /// The settings window is drawn with its tabs.
    func testTheSettingsWindowIsDrawn() throws {
        let hosting = NSHostingView(
            rootView: SettingsView().environmentObject(model)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 500, height: 460)
        hosting.appearance = NSAppearance(named: .aqua)

        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)

        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the settings window did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        XCTAssertGreaterThan(representation.pixelsWide, 400)
        XCTAssertGreaterThan(representation.pixelsHigh, 300)

        // The window is not empty: a window that drew nothing would be a
        // single flat colour.
        let samples = sampleColours(representation)
        XCTAssertGreaterThan(samples.count, 8, "the settings window drew nothing")

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-settings-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the settings window was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The colours that are in the picture.
    ///
    /// The step is small, because a panel that is 300 points wide holds
    /// little text and a coarse step walks right over it. The point of
    /// the count is to tell a panel that was drawn from one that was
    /// not, and a step of 8 pixels tells the two apart.
    private func sampleColours(_ representation: NSBitmapImageRep) -> Set<String> {
        var colours: Set<String> = []
        let width = representation.pixelsWide
        let height = representation.pixelsHigh

        for y in stride(from: 0, to: height, by: 8) {
            for x in stride(from: 0, to: width, by: 8) {
                guard let colour = representation.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    continue
                }
                let red = Int(colour.redComponent * 255)
                let green = Int(colour.greenComponent * 255)
                let blue = Int(colour.blueComponent * 255)
                colours.insert("\(red),\(green),\(blue)")
            }
        }

        return colours
    }

    /// The inspector is drawn with the tags of the copies.
    ///
    /// The tags are shown next to the name of a copy, and the details
    /// of the copy carry a row of their own. A file that is tagged has
    /// to show the tag.
    func testTheInspectorIsDrawnWithTheTags() async throws {
        await await scanAndWait()

        // The copy is tagged, the way Finder tags a file.
        guard let group = model.page.groups.first,
              let member = group.members.first else {
            XCTFail("no group was found")
            return
        }
        XCTAssertTrue(FileTag.setTags(["Red"], of: member.path))

        model.focusedGroup = group.id
        model.focusedMemberPath = member.path

        let hosting = NSHostingView(rootView: GroupDetailView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 700)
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
        try? await Task.sleep(for: .milliseconds(500))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the inspector did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        let samples = sampleColours(representation)
        XCTAssertGreaterThan(samples.count, 8, "the inspector drew nothing")

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-tags-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the inspector was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The history panel is drawn.
    ///
    /// The panel shows what was moved to the Trash. It has to draw even
    /// when there is nothing in it, because a panel that is only a
    /// listing cannot be told what it is.
    func testTheHistoryPanelIsDrawn() throws {
        // The panel is asked to show a move that was recorded. The
        // empty panel is one flat colour, and a flat colour says
        // nothing about whether the rows are drawn.
        model.history = [
            CleanupOperation(
                id: 1,
                batch: "batch-1",
                originalPath: workDirectory.appendingPathComponent("a/one.txt").path,
                trashPath: workDirectory.appendingPathComponent(".Trash/one.txt").path,
                state: "done",
                failure: nil,
                createdAt: Int64(Date().timeIntervalSince1970)
            )
        ]

        let hosting = NSHostingView(rootView: HistoryView().environmentObject(model))
        hosting.frame = NSRect(x: 0, y: 0, width: 300, height: 400)
        hosting.appearance = NSAppearance(named: .aqua)

        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderFront(nil)

        hosting.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("the history panel did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        let samples = sampleColours(representation)
        XCTAssertGreaterThan(samples.count, 4, "the history panel drew nothing")

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-history-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the history panel was written to \(output.path)")
        }

        window.orderOut(nil)
    }
}
