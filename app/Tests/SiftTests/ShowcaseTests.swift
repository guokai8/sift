import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Renders the app with data that looks like a real scan.
///
/// The pictures are made of the system's own images, so that the
/// thumbnails are real and not a grey box. The file names, the sizes and
/// the paths are the ones a real scan produces.
@MainActor
final class ShowcaseTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-showcase-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        for folder in ["Documents", "Downloads", "Pictures", "Desktop"] {
            try FileManager.default.createDirectory(
                at: workDirectory.appendingPathComponent(folder),
                withIntermediateDirectories: true
            )
        }

        // The same content, in several places, with real content in it.
        let report = String(repeating: "Quarterly report of the findings.\n", count: 900)
        for (folder, name) in [
            ("Documents", "Q3 Report.txt"),
            ("Downloads", "q3-report-final.txt"),
            ("Desktop", "Q3 Report (copy).txt"),
        ] {
            try report.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        let notes = String(repeating: "Meeting notes.\n", count: 120)
        for (folder, name) in [("Documents", "notes.md"), ("Downloads", "notes.md")] {
            try notes.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        // A picture, copied to two places, so that the thumbnails and
        // the picture detection have something real to work with.
        let picture = URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic")
            .resolvingSymlinksInPath()
        if FileManager.default.fileExists(atPath: picture.path) {
            for folder in ["Pictures", "Desktop"] {
                try? FileManager.default.copyItem(
                    at: picture,
                    to: workDirectory.appendingPathComponent(folder)
                        .appendingPathComponent("DefaultDesktop.heic")
                )
            }
        }

        // A few more kinds of file, so that the categories of the
        // results have something in them.
        let code = String(repeating: "func main() { print(\"hello\") }\n", count: 40)
        for (folder, name) in [("Documents", "main.swift"), ("Downloads", "main.swift")] {
            try code.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        let archive = String(repeating: "compressed bytes\n", count: 300)
        for (folder, name) in [("Downloads", "backup.zip"), ("Desktop", "backup.zip")] {
            try archive.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        let song = String(repeating: "audio bytes\n", count: 200)
        for (folder, name) in [("Pictures", "song.mp3"), ("Desktop", "song.mp3")] {
            try song.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

        // A file in no kind of its own, so that the "Other" category has
        // something in it.
        let other = String(repeating: "unknown bytes\n", count: 90)
        for (folder, name) in [("Documents", "data.xyzzy"), ("Downloads", "data.xyzzy")] {
            try other.write(
                to: workDirectory.appendingPathComponent(folder).appendingPathComponent(name),
                atomically: true,
                encoding: .utf8
            )
        }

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
        while model.isScanning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    /// Draws a view and writes it out.
    private func draw<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) throws {
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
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
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
        else {
            XCTFail("\(name) did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-showcase-\(name).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the showcase \(name) was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The list of the groups, with real content in it.
    func testTheGroupListWithRealContent() async throws {
        await await scanAndWait()

        XCTAssertGreaterThan(model.page.total, 0)

        try draw(
            GroupListView().environmentObject(model),
            name: "groups",
            width: 620,
            height: 460
        )
    }

    /// The inspector, with a group that is focused.
    func testTheInspectorWithRealContent() async throws {
        await await scanAndWait()

        if let group = model.page.groups.first {
            model.focusedGroup = group.id
            model.focusedMemberPath = group.members.first?.path
        }

        try draw(
            GroupDetailView().environmentObject(model),
            name: "inspector",
            width: 340,
            height: 700
        )
    }

    /// The buckets of the organize mode, with real content in it.
    func testTheOrganizeModeWithRealContent() async throws {
        await await scanAndWait()
        await model.reloadBuckets()

        try draw(
            OrganizeView().environmentObject(model),
            name: "organize",
            width: 620,
            height: 460
        )
    }

    /// The sidebar of the window.
    func testTheSidebarWithRealContent() async throws {
        await await scanAndWait()

        try draw(
            SidebarView().environmentObject(model),
            name: "sidebar",
            width: 260,
            height: 520
        )
    }
}
