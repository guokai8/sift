import XCTest
@testable import Sift

/// Tests for the reading of the core's answers.
///
/// The core's answers are JSON. These tests check that the Swift side
/// reads them the way the core writes them, so that a change to either
/// side is caught here rather than in the window.
final class CoreAnswerTests: XCTestCase {
    /// The answer of `query_groups`.
    private let pageAnswer: [String: Any] = [
        "groups": [
            [
                "id": 42,
                "size": 1024,
                "hash": "abcdef",
                "identical_metadata": false,
                "members": [
                    [
                        "path": "/tmp/a.txt",
                        "volume": 1,
                        "size": 1024,
                        "mtime": 1_700_000_000,
                        "hard_link": false,
                        "verification": "Verified",
                        "keeper": true,
                    ],
                    [
                        "path": "/tmp/b.txt",
                        "volume": 1,
                        "size": 1024,
                        "mtime": 1_700_000_001,
                        "hard_link": true,
                        "verification": "Verified",
                        "keeper": false,
                    ],
                ],
            ]
        ],
        "total": 1,
        "duplicate_data": 1024,
        "files": 2,
    ]

    /// The answer as the bytes of JSON.
    private var pageData: Data {
        try! JSONSerialization.data(withJSONObject: pageAnswer)
    }

    func testGroupsAreRead() {
        let page = GroupPage.read(pageData)

        XCTAssertEqual(page.total, 1)
        XCTAssertEqual(page.files, 2)
        XCTAssertEqual(page.duplicateData, 1024)
        XCTAssertEqual(page.groups.count, 1)

        let group = page.groups[0]
        XCTAssertEqual(group.id, 42)
        XCTAssertEqual(group.size, 1024)
        XCTAssertFalse(group.hasIdenticalMetadata)
        XCTAssertEqual(group.copyCount, 2)
        XCTAssertEqual(group.displayName, "a.txt")
        XCTAssertEqual(group.duplicateDataText, "1 KB")
    }

    func testMembersAreRead() {
        let group = GroupPage.read(pageData).groups[0]

        XCTAssertEqual(group.members.count, 2)

        let first = group.members[0]
        XCTAssertEqual(first.path, "/tmp/a.txt")
        XCTAssertEqual(first.name, "a.txt")
        XCTAssertEqual(first.directory, "/tmp")
        XCTAssertEqual(first.size, 1024)
        XCTAssertTrue(first.isKeeper)
        XCTAssertFalse(first.isHardLink)
        XCTAssertEqual(first.modifiedDate.timeIntervalSince1970, 1_700_000_000)

        let second = group.members[1]
        XCTAssertTrue(second.isHardLink)
        XCTAssertFalse(second.isKeeper)
    }

    func testAnEmptyAnswerIsAnEmptyPage() {
        let page = GroupPage.read(Data())

        XCTAssertEqual(page.total, 0)
        XCTAssertTrue(page.groups.isEmpty)
    }

    func testThePlanIsRead() {
        let plan = CleanupPlan.read(try! JSONSerialization.data(withJSONObject: [
            "targets": [
                [
                    "path": "/tmp/a.txt",
                    "group": 42,
                    "volume": 1,
                    "size": 1024,
                    "operation_id": 7,
                ]
            ],
            "refusals": [
                [
                    "target": ["path": "/tmp/c.txt", "group": 43, "volume": 1, "size": 10],
                    "reason": "the volume is offline",
                ]
            ],
            "keepers": [
                ["group": 42, "path": "/tmp/b.txt", "volume": 1]
            ],
        ] as [String: Any]))

        XCTAssertEqual(plan.targets.count, 1)
        XCTAssertEqual(plan.targets[0].operationId, 7)
        XCTAssertEqual(plan.targets[0].path, "/tmp/a.txt")
        XCTAssertEqual(plan.refusals.count, 1)
        XCTAssertEqual(plan.refusals[0].reason, "the volume is offline")
        XCTAssertEqual(plan.keepers.count, 1)
        XCTAssertEqual(plan.keepers[0].path, "/tmp/b.txt")
    }
}
