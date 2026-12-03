import XCTest
@testable import Sift

/// Tests for the scan that the folder browser starts.
///
/// The browser is where the user looks at the disk, and so it is where
/// the user says what to scan. The folder that the browser is showing
/// is the folder that is scanned.
@MainActor
final class BrowserScanTests: XCTestCase {
    /// The directory the synthetic tree lives in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-browserscan-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDirectory,
            withIntermediateDirectories: true
        )

        model = AppModel()
        model.browser.model = model
    }

    override func tearDown() async throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
        model = nil
        try await super.tearDown()
    }

    /// The folder that the browser shows is the folder that is scanned.
    func testTheFolderInTheBrowserIsScanned() async {
        await model.browser.show(workDirectory)

        await model.scanBrowserFolder()

        XCTAssertEqual(model.selectedFolders, [workDirectory])
        XCTAssertTrue(model.isScanning || model.hasScanned)
    }

    /// The drives that were picked are let go of, because the user has
    /// said where to look.
    func testThePickedDrivesAreLetGoOf() async {
        model.selectedVolumeIndices = [0]
        await model.browser.show(workDirectory)

        await model.scanBrowserFolder()

        XCTAssertTrue(model.selectedVolumeIndices.isEmpty)
    }

    /// A scan without a folder in the browser is refused, and it says
    /// why.
    func testAScanWithoutAFolderIsRefused() async {
        await model.scanBrowserFolder()

        XCTAssertNotNil(model.lastError)
        XCTAssertFalse(model.hasScanned)
    }
}
