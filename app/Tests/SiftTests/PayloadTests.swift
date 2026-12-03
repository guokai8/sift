import XCTest
@testable import Sift

/// Tests for the bridge's payload.
final class PayloadTests: XCTestCase {
    /// A command with a missing value is written without it.
    ///
    /// The core's fields are optional, and a missing key is how the core
    /// is told that there is no value. A `null` would mean something
    /// else, and `JSONSerialization` refuses to write a Swift `nil` at
    /// all.
    func testAMissingValueIsLeftOut() throws {
        let command: [String: Any] = [
            "command": "query_groups",
            "limit": 100,
            "offset": 0,
            "search": nil as String?,
            "volume": nil as Int?,
        ]

        let clean = Core.sanitize(command)
        let data = try JSONSerialization.data(withJSONObject: clean ?? [:])
        let text = String(decoding: data, as: UTF8.self)

        XCTAssertFalse(text.contains("null"), "the payload holds a null: \(text)")
        XCTAssertTrue(text.contains("query_groups"))

        // The keys that have no value are gone.
        let read = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNil(read?["search"])
        XCTAssertNil(read?["volume"])
        XCTAssertEqual(read?["limit"] as? Int, 100)
    }

    /// The values that are there are kept.
    func testTheValuesAreKept() throws {
        let command: [String: Any] = [
            "command": "query_groups",
            "limit": 50,
            "offset": 10,
            "search": "report",
            "volume": 3,
        ]

        let clean = Core.sanitize(command)
        let data = try JSONSerialization.data(withJSONObject: clean ?? [:])
        let read = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        XCTAssertEqual(read?["limit"] as? Int, 50)
        XCTAssertEqual(read?["offset"] as? Int, 10)
        XCTAssertEqual(read?["search"] as? String, "report")
        XCTAssertEqual(read?["volume"] as? Int, 3)
    }

    /// The values inside an array are kept.
    func testTheValuesInAnArrayAreKept() throws {
        let command: [String: Any] = [
            "command": "start_scan",
            "roots": [
                ["path": "/tmp/a", "volume": 0],
                ["path": "/tmp/b", "volume": 1],
            ],
        ]

        let clean = Core.sanitize(command)
        let data = try JSONSerialization.data(withJSONObject: clean ?? [:])
        let read = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let roots = read?["roots"] as? [[String: Any]]

        XCTAssertEqual(roots?.count, 2)
        XCTAssertEqual(roots?[0]["path"] as? String, "/tmp/a")
        XCTAssertEqual(roots?[1]["volume"] as? Int, 1)
    }

    /// A missing value inside a nested object is left out too.
    func testAMissingValueInANestedObjectIsLeftOut() throws {
        let command: [String: Any] = [
            "command": "register_volumes",
            "volumes": [
                [
                    "index": 0,
                    "name": "Macintosh HD",
                    "mount": "/",
                    "uuid": nil as String?,
                    "fs_type": "apfs",
                ]
            ],
        ]

        let clean = Core.sanitize(command)
        let data = try JSONSerialization.data(withJSONObject: clean ?? [:])
        let read = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let volumes = read?["volumes"] as? [[String: Any]]

        XCTAssertEqual(volumes?.count, 1)
        XCTAssertNil(volumes?[0]["uuid"])
        XCTAssertEqual(volumes?[0]["fs_type"] as? String, "apfs")
    }
}
