import XCTest
@testable import Sift

/// Tests for the categories the results are shown in.
///
/// The user wants to see the images together and the documents
/// together. The category is the kind of file the app already knows, so
/// a `.JPG` file is an image and a file with no extension is in none of
/// the kinds.
@MainActor
final class CategoryTests: XCTestCase {
    /// The kind a path belongs to.
    func testTheKindIsFoundFromTheExtension() {
        XCTAssertEqual(FileKind.kind(of: "/a/b/photo.jpg"), .images)
        XCTAssertEqual(FileKind.kind(of: "/a/b/photo.JPG"), .images)
        XCTAssertEqual(FileKind.kind(of: "/a/b/report.pdf"), .documents)
        XCTAssertEqual(FileKind.kind(of: "/a/b/archive.zip"), .archives)
        XCTAssertEqual(FileKind.kind(of: "/a/b/song.mp3"), .audio)
        XCTAssertEqual(FileKind.kind(of: "/a/b/clip.mov"), .video)
        XCTAssertEqual(FileKind.kind(of: "/a/b/main.swift"), .code)
    }

    /// A file the app has never heard of is in no kind.
    func testAnUnknownFileIsInNoKind() {
        XCTAssertNil(FileKind.kind(of: "/a/b/thing.xyzzy"))
        XCTAssertNil(FileKind.kind(of: "/a/b/noextension"))
    }

    /// The category of a path is the kind, and the files that are in no
    /// kind are in the category of their own.
    func testTheCategoryFollowsTheKind() {
        XCTAssertEqual(FileCategory.category(of: "/a/b/photo.jpg"), .images)
        XCTAssertEqual(FileCategory.category(of: "/a/b/thing.xyzzy"), .other)
        XCTAssertEqual(FileCategory.category(of: "/a/b/noextension"), .other)
    }

    /// The groups are grouped by the category of their first copy, and
    /// the categories come in the order of the app's own list.
    func testTheGroupsAreGroupedByCategory() {
        let groups = [
            makeGroup(id: 1, path: "/a/one.txt", copies: 2),
            makeGroup(id: 2, path: "/a/photo.jpg", copies: 2),
            makeGroup(id: 3, path: "/a/clip.mov", copies: 3),
            makeGroup(id: 4, path: "/a/other.xyzzy", copies: 2),
        ]

        let sections = groups.groupedByCategory()

        XCTAssertEqual(sections.map { $0.category }, [.images, .documents, .video, .other])
        XCTAssertEqual(sections[0].groupCount, 1)
        XCTAssertEqual(sections[0].fileCount, 2)
        XCTAssertEqual(sections[2].fileCount, 3)
    }

    /// A section says how much space can be freed in it.
    func testTheSectionCountsTheSpace() {
        let groups = [
            makeGroup(id: 1, path: "/a/one.txt", copies: 3, size: 100),
            makeGroup(id: 2, path: "/a/two.txt", copies: 2, size: 50),
        ]

        let sections = groups.groupedByCategory()

        XCTAssertEqual(sections.count, 1)
        XCTAssertEqual(sections[0].groupCount, 2)
        XCTAssertEqual(sections[0].fileCount, 5)
        // 100 * 2 + 50 * 1
        XCTAssertEqual(sections[0].duplicateData, 250)
        // 100 * 3 + 50 * 2
        XCTAssertEqual(sections[0].totalSize, 400)
    }

    /// A group that is in no category at all makes no section.
    func testEmptyGroupsMakeNoSection() {
        XCTAssertTrue([DuplicateGroup]().groupedByCategory().isEmpty)
    }

    /// Makes a group of copies of one file.
    private func makeGroup(id: UInt64, path: String, copies: Int, size: UInt64 = 10) -> DuplicateGroup {
        let members = (0..<copies).map { index in
            GroupMember(
                path: index == 0 ? path : "/other/\(index)/copy",
                volume: 0,
                size: size,
                modified: 0,
                inode: UInt64(index),
                device: 0,
                hardLinkCount: 1,
                isHardLink: false,
                verification: "Pending",
                isKeeper: false
            )
        }

        return DuplicateGroup(
            id: id,
            size: size,
            hash: "",
            hasIdenticalMetadata: true,
            members: members
        )
    }
}
