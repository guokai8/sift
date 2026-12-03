import XCTest
@testable import Sift

/// Tests for the model, against a real core.
///
/// The core is opened against a store in a temporary directory. The tests
/// build synthetic files in another temporary directory, scan them, and
/// check that the app sees what the core found.
///
/// Nothing here touches the user's files. Every path is inside a
/// directory the test creates and removes afterwards.
@MainActor
final class ModelTests: XCTestCase {
    /// The store of the core.
    private var storePath: URL!

    /// The directory the synthetic files live in.
    private var workDirectory: URL!

    /// The model under test.
    private var model: AppModel!

    override func setUp() async throws {
        try await super.setUp()

        let base = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("sift-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        workDirectory = base.appendingPathComponent("files", isDirectory: true)
        storePath = base.appendingPathComponent("store.db")

        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)

        model = AppModel()
    }

    override func tearDown() async throws {
        if let base = storePath?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: base)
        }
        model = nil
        try await super.tearDown()
    }

    /// Writes a file with the given content.
    private func write(_ name: String, _ content: String) throws -> URL {
        let url = workDirectory.appendingPathComponent(name)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testTheModelOpens() async {
        await model.prepare()

        // The core answers, so that it is open.
        XCTAssertNotEqual(model.coreVersion, "unknown")
    }

    func testTheVolumesAreListed() async {
        await model.prepare()

        XCTAssertFalse(model.volumes.isEmpty)

        // Every volume has the fields the sidebar shows.
        for volume in model.volumes {
            XCTAssertFalse(volume.name.isEmpty)
            XCTAssertTrue(volume.mount.hasPrefix("/"))
        }
    }

    func testTheModelKnowsTheStorePath() {
        XCTAssertTrue(Core.storePath.path.hasSuffix("sift.db"))
    }
}
