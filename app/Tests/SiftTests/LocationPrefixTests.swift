import XCTest
@testable import Sift

/// Tests for the prefix that says whether a file is in a location.
///
/// The prefix is worked out once for a page of results, and then used
/// for every file of it. It must answer exactly what the old answer
/// answered, or a file would be shown in a place it does not belong
/// to, or hidden in a place it does.
@MainActor
final class LocationPrefixTests: XCTestCase {
    /// A volume, for the tests.
    private func volume(index: UInt32, mount: String) -> Volume {
        Volume(
            index: index,
            name: "Test \(index)",
            mount: mount,
            uuid: nil,
            fileSystem: "apfs",
            isInternal: true,
            isRemovable: false,
            isReadOnly: false,
            capacity: nil,
            freeSpace: nil
        )
    }

    /// The prefix answers the same as the search over the volumes.
    func testThePrefixAnswersTheSameAsTheSearch() {
        let volumes = [
            volume(index: 0, mount: "/"),
            volume(index: 1, mount: "/Volumes/Work"),
        ]
        let byIndex = Dictionary(uniqueKeysWithValues: volumes.map { ($0.index, $0) })

        let paths = [
            "/",
            "/Users",
            "/Users/me/photo.jpg",
            "/Volumes/Work",
            "/Volumes/Work/file.txt",
            "/Volumes/Workplace/file.txt",
        ]

        for index in 0...1 {
            let location = ScanLocation.volume(UInt32(index))
            let prefix = location.pathPrefix(volumesByIndex: byIndex)

            for path in paths {
                XCTAssertEqual(
                    location.contains(path: path, prefix: prefix),
                    location.contains(path: path, volumes: volumes),
                    "the prefix and the search disagree about \(path)"
                )
            }
        }
    }

    /// A folder holds the files under it, and the folder itself.
    func testAFolderHoldsItsOwnFiles() {
        let folder = URL(fileURLWithPath: "/Users/me/Work")
        let location = ScanLocation.folder(folder)
        let prefix = location.pathPrefix(volumesByIndex: [:])

        XCTAssertEqual(prefix, "/Users/me/Work/")
        XCTAssertTrue(location.contains(path: "/Users/me/Work/a.txt", prefix: prefix))
        XCTAssertTrue(location.contains(path: "/Users/me/Work/", prefix: prefix))
        XCTAssertFalse(location.contains(path: "/Users/me/Workplace/a.txt", prefix: prefix))
        XCTAssertFalse(location.contains(path: "/Users/me/a.txt", prefix: prefix))
    }

    /// All the locations hold every file.
    func testAllTheLocationsHoldEveryFile() {
        let location = ScanLocation.all
        let prefix = location.pathPrefix(volumesByIndex: [:])

        XCTAssertNil(prefix)
        XCTAssertTrue(location.contains(path: "/anything/at/all", prefix: prefix))
    }
}
