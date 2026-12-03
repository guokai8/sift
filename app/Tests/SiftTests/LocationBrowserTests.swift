import XCTest
@testable import Sift

/// Tests for the place the app is looking at, and the browser.
///
/// When the user picks a drive or a folder, the browser shows that
/// place, so that the panel on the left and the results in the middle
/// agree on where the app is.
@MainActor
final class LocationBrowserTests: XCTestCase {
    /// The directory the synthetic tree lives in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-location-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDirectory,
            withIntermediateDirectories: true
        )
        try "a file".write(
            to: workDirectory.appendingPathComponent("one.txt"),
            atomically: true,
            encoding: .utf8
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

    /// A folder that is picked is shown in the browser.
    func testAFolderIsShownInTheBrowser() async {
        await model.chooseLocation(.folder(workDirectory))

        XCTAssertEqual(model.currentLocation, .folder(workDirectory))
        XCTAssertTrue(model.isBrowserVisible, "the browser is not shown")
        XCTAssertEqual(model.browser.path, workDirectory)
        XCTAssertEqual(model.browser.entries.count, 1)
    }

    /// All the locations are the root of the disk.
    func testAllTheLocationsIsTheRoot() async {
        await model.chooseLocation(.all)

        XCTAssertEqual(model.currentLocation, .all)
        XCTAssertTrue(model.isBrowserVisible)
        XCTAssertEqual(model.browser.path?.path, "/")
    }

    /// A drive is shown by where it is mounted.
    func testADriveIsShownByItsMount() async throws {
        guard let volume = model.volumes.first else {
            throw XCTSkip("no volumes on this Mac")
        }

        await model.chooseLocation(.volume(volume.index))

        XCTAssertEqual(model.currentLocation, .volume(volume.index))
        XCTAssertTrue(model.isBrowserVisible)
        XCTAssertEqual(model.browser.path?.path, volume.mount)
    }

    /// The browser is not on the back stack after a place is picked.
    ///
    /// The place the app is looking at is not a place the user walked
    /// to, so the back button does not go back to it.
    func testAPickedPlaceIsNotOnTheBackStack() async {
        await model.chooseLocation(.folder(workDirectory))

        XCTAssertFalse(model.browser.canGoBack, "the picked place is on the back stack")
    }
}
