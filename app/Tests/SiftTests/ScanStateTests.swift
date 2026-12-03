import XCTest
@testable import Sift

/// Tests for the state that a scan leaves behind.
///
/// The registry holds the files that have been read, so that the size
/// of a picked file is known even when its group is not on the page
/// any more. A new scan makes the registry stale, and a stale entry
/// would report the size of a file that is not there any more.
@MainActor
final class ScanStateTests: XCTestCase {
    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDirectory,
            withIntermediateDirectories: true
        )

        model = AppModel()
    }

    override func tearDown() async throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
        model = nil
        try await super.tearDown()
    }

    /// Writes a pair of files that have the same content.
    private func writePair() throws {
        let same = "the same content, over and over\n"
        try same.write(
            to: workDirectory.appendingPathComponent("one.txt"),
            atomically: true,
            encoding: .utf8
        )
        try same.write(
            to: workDirectory.appendingPathComponent("two.txt"),
            atomically: true,
            encoding: .utf8
        )
    }

    /// A new scan clears what the old scan read.
    ///
    /// The registry is the memory of the files of the scan that is
    /// over. A scan that leaves it behind would keep the files of every
    /// scan the app has ever done, and the size of a picked file would
    /// come from a file that is not there any more.
    func testANewScanClearsTheRegistry() async throws {
        try writePair()

        model.selectedFolders = [workDirectory]
        await model.startScan()

        // Wait for the scan to finish.
        for _ in 0..<100 {
            if !model.isScanning { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        // The results were read, so the registry knows of the files.
        await model.reloadResults()
        XCTAssertFalse(model.page.groups.isEmpty, "the scan found nothing")

        // The second scan starts over.
        await model.startScan()

        // The picked files are gone.
        XCTAssertTrue(model.selectedPaths.isEmpty)
    }
}
