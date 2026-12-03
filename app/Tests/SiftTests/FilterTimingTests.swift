import XCTest
@testable import Sift

/// Tests for the filter that is applied when the typing stops.
///
/// A query is a query against the whole store, and running one for
/// every keystroke would ask the same question as many times as there
/// are letters in the word. The filter waits until the typing has
/// stopped, and then it runs once.
@MainActor
final class FilterTimingTests: XCTestCase {
    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()
        model = AppModel()
    }

    override func tearDown() async throws {
        model = nil
        try await super.tearDown()
    }

    /// A burst of typing is one filter, not one per letter.
    ///
    /// The filter is applied after a pause, so that a word does not
    /// cost a query for every letter in it.
    func testABurstOfTypingIsOneFilter() async throws {
        for text in ["p", "ph", "pho", "phot", "photo"] {
            await model.scheduleFilter(text)
        }

        // The pause has not passed yet, so nothing has been applied.
        XCTAssertEqual(model.searchText, "", "the filter was applied too early")

        // Wait for the pause to pass.
        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(model.searchText, "photo", "the last filter was not applied")
    }

    /// A filter that is asked for at once is applied at once.
    func testAFilterThatIsAskedForIsAppliedAtOnce() async {
        await model.applyFilter("photo")

        XCTAssertEqual(model.searchText, "photo")
    }

    /// A filter that is asked for at once forgets the pending one.
    ///
    /// The user presses Return while the paused filter is still
    /// waiting. The paused filter would ask the same question again,
    /// and the answer would be the same.
    func testAnImmediateFilterForgetsThePendingOne() async throws {
        await model.scheduleFilter("pho")
        await model.applyFilter("photo")

        try await Task.sleep(for: .milliseconds(400))

        XCTAssertEqual(model.searchText, "photo")
    }
}
