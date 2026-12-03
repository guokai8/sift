import XCTest
@testable import Sift

/// A test of the kind filter against files of many kinds.
@MainActor
final class LiveKindFilterTests: XCTestCase {
    func testTheFilterNarrowsAScanOfManyKinds() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("ds-live-\(UUID().uuidString)", isDirectory: true)
        let work = base.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

        for ext in ["pdf", "swift", "py", "png", "jpg", "txt", "md", "rs"] {
            // The content is different for every kind, so that every
            // kind is a group of its own.
            for name in ["a", "b"] {
                try "the content of \(ext)".write(
                    to: work.appendingPathComponent("\(name).\(ext)"),
                    atomically: true,
                    encoding: .utf8
                )
            }
        }

        let model = AppModel()
        model.selectedFolders = [work]
        await model.startScan()

        let deadline = Date().addingTimeInterval(60)
        while model.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isScanning)
        XCTAssertEqual(model.page.total, 8, "the scan did not find the eight kinds")

        // One kind at a time. The documents are the pdf, the txt and
        // the md, and the code is the swift, the py and the rs.
        await model.setResultKinds([.documents])
        XCTAssertEqual(model.page.total, 3, "the documents were not filtered")

        await model.setResultKinds([.code])
        XCTAssertEqual(model.page.total, 3, "the code was not filtered")

        await model.setResultKinds([.images])
        XCTAssertEqual(model.page.total, 2, "the images were not filtered")

        // Two kinds at a time.
        await model.setResultKinds([.documents, .code])
        XCTAssertEqual(model.page.total, 6, "the two kinds were not filtered")

        await model.setResultKinds([.documents, .images])
        XCTAssertEqual(model.page.total, 5, "the two kinds were not filtered")

        // An extension of the user's own.
        await model.setResultKinds([])
        await model.setCustomExtensions("md")
        XCTAssertEqual(model.page.total, 1, "the extension was not filtered")

        // Nothing at all.
        await model.setCustomExtensions("")
        XCTAssertEqual(model.page.total, 8, "the filter was not taken away")

        try? FileManager.default.removeItem(at: base)
    }
}
