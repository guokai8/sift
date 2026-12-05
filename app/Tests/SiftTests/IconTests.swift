import XCTest
import AppKit

/// The icon of the app.
///
/// The mark of the icon has to be readable at the small sizes: the
/// Dock and the list of a Finder window show the icon at sixteen
/// points, and a mark that is made of thin lines turns into a dark
/// blob there.
final class IconTests: XCTestCase {

    /// The path of the icon.
    private var iconURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // SiftTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // app
            .appendingPathComponent("Resources/AppIcon.icns")
    }

    /// The picture of the icon at the given size.
    private func picture(at size: Int) throws -> NSBitmapImageRep? {
        let data = try Data(contentsOf: iconURL)

        // The icon is a file of the type `icns`, which holds a picture
        // for every size the system asks for.
        guard let icon = NSImage(data: data),
              let tiff = icon.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else {
            return nil
        }

        // The picture of the wanted size is drawn from the one of the
        // icon.
        guard let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: size, height: size))

        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image)
    }

    /// The icon has a picture at every size the system asks for.
    func testTheIconHasEverySize() throws {
        XCTAssertTrue(FileManager.default.fileExists(atPath: iconURL.path))

        let data = try Data(contentsOf: iconURL)

        // The head of the file says how many pictures it holds and
        // where each one is.
        guard data.count > 8 else {
            return XCTFail("the icon file is too small to be an icon")
        }

        let count = data.withUnsafeBytes { raw -> UInt32 in
            let bytes = raw.bindMemory(to: UInt8.self)
            return (UInt32(bytes[4]) << 24) | (UInt32(bytes[5]) << 16)
                | (UInt32(bytes[6]) << 8) | UInt32(bytes[7])
        }

        XCTAssertGreaterThanOrEqual(count, 10, "the icon holds too few pictures")
    }

    /// The mark of the icon is readable at the size of the Dock.
    ///
    /// The mark is two blocks of colour. At sixteen points the blocks
    /// have to still be there: a mark that is made of thin lines would
    /// be gone, and the icon would be a dark blob.
    func testTheMarkIsReadableAtSixteenPoints() throws {
        guard let rep = try picture(at: 16) else {
            return XCTFail("the icon could not be drawn")
        }

        var bright = 0
        var dark = 0

        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                let luma = 0.299 * color.redComponent
                    + 0.587 * color.greenComponent
                    + 0.114 * color.blueComponent
                if luma > 0.65 { bright += 1 }
                if luma < 0.2 { dark += 1 }
            }
        }

        // The white square and the orange one are together about a
        // fifth of the icon at this size.
        XCTAssertGreaterThan(bright, 8, "the mark of the icon is gone at sixteen points")
        XCTAssertLessThan(dark, 200, "the icon is a dark blob at sixteen points")
    }

    /// The two squares of the mark are apart, so that the eye reads
    /// two things and not one.
    func testTheTwoSquaresAreApart() throws {
        guard let rep = try picture(at: 64) else {
            return XCTFail("the icon could not be drawn")
        }

        // The row through the middle of the icon.
        let middle = rep.pixelsHigh / 2

        // The columns that are bright are the white square, and the
        // columns that are orange are the other one.
        var whiteColumns: [Int] = []
        var accentColumns: [Int] = []

        for x in 0..<rep.pixelsWide {
            guard let color = rep.colorAt(x: x, y: middle) else { continue }
            let luma = 0.299 * color.redComponent
                + 0.587 * color.greenComponent
                + 0.114 * color.blueComponent
            let isOrange = color.redComponent > 0.6
                && color.greenComponent > 0.3
                && color.greenComponent < 0.85
                && color.blueComponent < 0.4

            if luma > 0.8 && !isOrange { whiteColumns.append(x) }
            if isOrange { accentColumns.append(x) }
        }

        XCTAssertFalse(whiteColumns.isEmpty, "the white square is not there")
        XCTAssertFalse(accentColumns.isEmpty, "the orange square is not there")
        XCTAssertGreaterThan(
            (accentColumns.min() ?? 0) - (whiteColumns.max() ?? 0),
            1,
            "the two squares are not apart"
        )
    }
}
