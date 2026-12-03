import XCTest
import SwiftUI
import AppKit
@testable import Sift

/// Tests that the new sheets draw and hold what they are supposed to.
@MainActor
final class SimilarAndEmptyTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-similar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDirectory.appendingPathComponent("pictures", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: workDirectory.appendingPathComponent("empty/deeper", isDirectory: true),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: workDirectory.appendingPathComponent("kept", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "a file".write(
            to: workDirectory.appendingPathComponent("kept/note.txt"),
            atomically: true,
            encoding: .utf8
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

    /// The empty folders are found and are the ones that hold nothing.
    func testTheEmptyFoldersAreFound() async {
        model.selectedFolders = [workDirectory]
        await model.findEmptyFolders()

        let deadline = Date().addingTimeInterval(20)
        while model.isFindingEmptyFolders && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isFindingEmptyFolders, "the search did not finish in time")

        let paths = model.emptyFolderPage.folders.map(\.path)

        XCTAssertTrue(paths.contains { $0.hasSuffix("empty/deeper") })
        XCTAssertTrue(paths.contains { $0.hasSuffix("empty") })
        XCTAssertFalse(paths.contains { $0.hasSuffix("kept") }, "a folder with a file was found")
    }

    /// The sheet of the empty folders draws.
    func testTheEmptyFoldersSheetIsDrawn() async throws {
        model.selectedFolders = [workDirectory]
        await model.findEmptyFolders()

        let deadline = Date().addingTimeInterval(20)
        while model.isFindingEmptyFolders && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        let hosting = NSHostingView(
            rootView: EmptyFoldersSheet().environmentObject(model)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 560, height: 420)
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
            XCTFail("the sheet did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        XCTAssertGreaterThan(representation.pixelsWide, 400)

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-empty-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the empty folders sheet was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The sheet of the similar pictures draws.
    ///
    /// The sheet is shown with nothing in it, because the pictures of
    /// the test are not pictures. A sheet that cannot draw itself when
    /// it is empty is a sheet that cannot be trusted when it is not.
    func testTheSimilarPicturesSheetIsDrawn() async throws {
        let hosting = NSHostingView(
            rootView: SimilarImagesSheet().environmentObject(model)
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 460)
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
            XCTFail("the sheet did not draw")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)

        XCTAssertGreaterThan(representation.pixelsWide, 400)

        let output = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-similar-\(UUID().uuidString).png")
        if let png = representation.representation(using: .png, properties: [:]) {
            try png.write(to: output)
            print("the similar pictures sheet was written to \(output.path)")
        }

        window.orderOut(nil)
    }

    /// The pictures that look the same are found.
    ///
    /// The test uses the system's own wallpaper, converted into two
    /// formats, because a picture that is drawn by hand has no edges
    /// for the hash to find.
    func testTheSimilarPicturesAreFound() async throws {
        // The wallpaper of the system is a link to the real picture, and a
        // link is not a picture the scanner reads. The real file is used.
        let source = URL(
            fileURLWithPath: "/System/Library/Wallpapers/.default/DefaultAerial.heic"
        )
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw XCTSkip("the system has no wallpaper to compare")
        }

        let pictures = workDirectory.appendingPathComponent("pictures", isDirectory: true)
        let heic = pictures.appendingPathComponent("one.heic")
        let jpeg = pictures.appendingPathComponent("one.jpg")

        try FileManager.default.copyItem(at: source, to: heic)

        let converted = try runSips(["-s", "format", "jpeg", heic.path, "--out", jpeg.path])
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: jpeg.path),
            "the picture was not converted: \(converted)"
        )

        model.selectedFolders = [workDirectory]
        await model.findSimilarImages()

        let deadline = Date().addingTimeInterval(60)
        while model.isFindingSimilar && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isFindingSimilar, "the search did not finish in time")
        XCTAssertGreaterThan(model.similarPage.hashed, 0, "no picture was read")
        XCTAssertEqual(
            model.similarPage.groups.count,
            1,
            """
            the two copies of the same picture were not grouped: \
            hashed \(model.similarPage.hashed), \
            unreadable \(model.similarPage.unreadable), \
            groups \(model.similarPage.groups.count)
            """
        )
    }
    /// Runs sips and returns what it said.
    private func runSips(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
        process.arguments = arguments

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return String(decoding: data, as: UTF8.self)
    }
}
