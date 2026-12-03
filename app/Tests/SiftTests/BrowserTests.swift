import XCTest
@testable import Sift

/// Tests for the folder browser.
///
/// The browser reads a directory through the core. The tests build a
/// small directory tree in a temporary directory and check that the
/// browser shows what is in it, and that it does not read anything it
/// was not asked to.
@MainActor
final class BrowserTests: XCTestCase {
    /// The directory the synthetic tree lives in.
    private var workDirectory: URL!

    /// The browser under test.
    private var browser: FolderBrowser!

    override func setUp() async throws {
        try await super.setUp()

        workDirectory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: workDirectory.appendingPathComponent("inner"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: workDirectory.appendingPathComponent("other"),
            withIntermediateDirectories: true
        )
        try "a file".write(
            to: workDirectory.appendingPathComponent("one.txt"),
            atomically: true,
            encoding: .utf8
        )
        try "another file".write(
            to: workDirectory.appendingPathComponent("two.txt"),
            atomically: true,
            encoding: .utf8
        )
    }

    override func tearDown() async throws {
        if let workDirectory {
            try? FileManager.default.removeItem(at: workDirectory)
        }
        browser = nil
        try await super.tearDown()
    }

    /// The browser lists what is in a directory.
    func testTheBrowserListsTheDirectory() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory)

        XCTAssertEqual(browser.path, workDirectory)
        XCTAssertEqual(browser.listing?.files, 2)
        XCTAssertEqual(browser.listing?.directories, 2)
        XCTAssertEqual(browser.entries.count, 4)
    }

    /// The browser goes into a subdirectory and back out again.
    func testTheBrowserWalksInAndOut() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory)

        await browser.open(workDirectory.appendingPathComponent("inner"))
        XCTAssertEqual(browser.path?.lastPathComponent, "inner")
        XCTAssertTrue(browser.entries.isEmpty, "the empty folder has entries")
        XCTAssertTrue(browser.canGoBack)

        await browser.goBack()
        XCTAssertEqual(browser.path, workDirectory)
        XCTAssertEqual(browser.entries.count, 4)
    }

    /// The browser goes up to the folder above.
    func testTheBrowserGoesUp() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory.appendingPathComponent("inner"))

        await browser.goUp()
        XCTAssertEqual(
            browser.path?.standardizedFileURL.path,
            workDirectory.standardizedFileURL.path
        )
    }

    /// Nothing is read until a directory is opened.
    func testNothingIsReadBeforeADirectoryIsOpened() {
        let browser = FolderBrowser()

        XCTAssertNil(browser.path)
        XCTAssertNil(browser.listing)
        XCTAssertTrue(browser.entries.isEmpty)
    }

    /// A place shown without being walked to does not go on the back
    /// stack.
    ///
    /// The place the app is looking at is not a place the user walked
    /// to, so the back button does not go back to it.
    func testAShownPlaceIsNotOnTheBackStack() async {
        let browser = FolderBrowser()
        await browser.show(workDirectory)

        XCTAssertEqual(browser.path, workDirectory)
        XCTAssertEqual(browser.entries.count, 4)
        XCTAssertFalse(browser.canGoBack, "the shown place is on the back stack")
    }

    /// A folder can be picked.
    ///
    /// The list of the browser takes a selection, the way the list of
    /// the Finder does. A folder that is picked is the folder the
    /// buttons of the browser act on.
    func testAFolderCanBePicked() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory)

        let folder = browser.entries.first { $0.isDirectory }
        XCTAssertNotNil(folder, "the listing has no folder in it")

        browser.selectedPath = folder?.path

        XCTAssertEqual(browser.selectedFolder?.path, folder?.path)
        XCTAssertEqual(browser.selectedFolder?.lastPathComponent, folder?.name)
    }

    /// A file that is picked is not a folder.
    ///
    /// The browser is there to look at folders, and a file that is
    /// picked is not one.
    func testAFileThatIsPickedIsNotAFolder() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory)

        let file = browser.entries.first { !$0.isDirectory }
        XCTAssertNotNil(file, "the listing has no file in it")

        browser.selectedPath = file?.path

        XCTAssertNil(browser.selectedFolder)
    }

    /// The pick is dropped when another folder is shown.
    ///
    /// The pick is of the folder that was shown, and the folder that is
    /// shown is a different one now. The pick of the old folder does
    /// not stay on the screen.
    func testThePickIsDroppedWhenAnotherFolderIsShown() async {
        let browser = FolderBrowser()
        await browser.open(workDirectory)

        let folder = browser.entries.first { $0.isDirectory }
        browser.selectedPath = folder?.path
        XCTAssertNotNil(browser.selectedFolder)

        await browser.open(workDirectory.appendingPathComponent("inner"))

        XCTAssertNil(browser.selectedPath)
        XCTAssertNil(browser.selectedFolder)
    }
}
