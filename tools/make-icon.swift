#!/usr/bin/env swift
//
// make-icon.swift -- draws the icon of the app.
//
// The icon is drawn with Core Graphics and written out as the PNGs
// that `iconutil` needs. The icon is a stack of three sheets of paper:
// the same file, three times over.
//
// The shapes are drawn at four times the size they are written at, and
// then made smaller, so that the edges are smooth and not stepped.
//
// Usage:
//   swift make-icon.swift <output directory>
//

import AppKit
import CoreGraphics
import Foundation

/// The size everything is drawn at, before it is made smaller.
let scale = 4

/// The size of the icon.
let size = 1024

/// The canvas the icon is drawn on.
let canvas = CGSize(width: size * scale, height: size * scale)

/// A colour, as a tuple of the parts.
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

/// The colour of the top of the background.
let top = rgb(58, 66, 82)

/// The colour of the bottom of the background.
let bottom = rgb(20, 24, 31)

/// The colour of the mark.
let paper = rgb(255, 255, 255)

/// The colour of the accent.
let accent = rgb(255, 176, 46)

/// The path of the shape macOS uses for an icon.
///
/// The corners of the shape are not round: they are one smooth curve
/// that runs into the sides. The shape is drawn from four curves, each
/// of which is a quarter of a circle that is a little wider than it is
/// tall, and the curve is sampled into many points so that it is
/// smooth.
func squircle(_ rect: CGRect) -> CGPath {
    // The shape of an icon of macOS is a superellipse: the exponent is
    // 5, so that the sides are straight for most of their length and
    // the corners are one smooth curve.
    let exponent = 5.0
    let samples = 256

    let halfWidth = rect.width / 2
    let halfHeight = rect.height / 2
    let centerX = rect.midX
    let centerY = rect.midY

    let path = CGMutablePath()

    for step in 0...samples {
        let angle = CGFloat(step) / CGFloat(samples) * 2 * .pi
        let cosA = Double(cos(angle))
        let sinA = Double(sin(angle))

        // The sign of the part is kept apart from the power of it: a
        // power of a negative number with a fraction is not a number.
        func shaped(_ value: Double) -> CGFloat {
            let magnitude = pow(value.magnitude, 2 / exponent)
            return CGFloat(value < 0 ? -magnitude : magnitude)
        }

        let x = centerX + halfWidth * shaped(cosA)
        let y = centerY + halfHeight * shaped(sinA)

        if step == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }

    path.closeSubpath()
    return path
}

/// Draws the icon on a context of the given size.
///
/// The context is in the unit of the drawing, so that the same drawing
/// is used for every size and only the scale changes.
func draw(_ context: CGContext, size: CGFloat) {
    // The background.
    let shape = squircle(CGRect(x: 0, y: 0, width: size, height: size))
    context.saveGState()
    context.addPath(shape)
    context.clip()

    // The gradient of the background: darker at the bottom.
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [top, bottom] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: size * 0.2, y: size),
        end: CGPoint(x: size * 0.8, y: 0),
        options: []
    )

    // A light that comes from the top left, so that the shape has a
    // direction and is not a flat piece of colour.
    let glow = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)] as CFArray,
        locations: [0, 1]
    )!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: size * 0.3, y: size * 0.82),
        startRadius: 0,
        endCenter: CGPoint(x: size * 0.3, y: size * 0.82),
        endRadius: size * 0.62,
        options: []
    )

    context.restoreGState()

    // The rim of the shape.
    //
    // The edge of an icon of macOS is a thin bright line at the top and
    // a thin dark line at the bottom. The rim is drawn inside the
    // shape, so that it does not blur away when the icon is made
    // smaller.
    context.saveGState()
    context.addPath(shape)
    context.clip()
    context.setStrokeColor(rgb(255, 255, 255, 0.22))
    context.setLineWidth(size * 0.006)
    context.addPath(shape)
    context.strokePath()
    context.restoreGState()

    // The mark: three sheets of paper, one behind the other.
    //
    // The sheets are the same shape and the same size, and they are
    // moved a little to the left and down every time. What is left of
    // the sheet behind is a narrow edge, and the three edges make a
    // stack.
    let sheetWidth = size * 0.40
    let sheetHeight = size * 0.50
    let corner = size * 0.055
    let step = size * 0.062

    let sheets: [(offset: CGFloat, opacity: Double)] = [
        (2, 0.26),
        (1, 0.48),
        (0, 1.0),
    ]

    for (index, sheet) in sheets.enumerated() {
        let x = size * 0.5 - sheetWidth / 2 - step * CGFloat(sheet.offset)
        let y = size * 0.5 - sheetHeight / 2 - step * CGFloat(sheet.offset)
        let rect = CGRect(x: x, y: y, width: sheetWidth, height: sheetHeight)

        // The shadow of the sheet that is in front falls on the one
        // behind it.
        if index == sheets.count - 1 {
            context.saveGState()
            context.setShadow(
                offset: CGSize(width: 0, height: -size * 0.012),
                blur: size * 0.045,
                color: rgb(0, 0, 0, 0.35)
            )
        } else {
            context.saveGState()
        }

        context.setFillColor(paper.copy(alpha: sheet.opacity)!)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()

        context.restoreGState()
    }

    // The front sheet is white, and the lines on it are the content of
    // the file. The last line is the accent colour: it is the line
    // that was found twice.
    let frontX = size * 0.5 - sheetWidth / 2
    let frontY = size * 0.5 - sheetHeight / 2
    let inset = sheetWidth * 0.16
    let lineHeight = size * 0.028
    let gap = size * 0.062

    let lines: [(CGFloat, Double)] = [
        (0.0, 0.30),
        (1.0, 0.30),
        (2.0, 0.30),
        (3.0, 0.30),
    ]

    for (line, opacity) in lines {
        let y = frontY + sheetHeight * 0.62 - gap * CGFloat(line)
        let width = sheetWidth - inset * 2
        let rect = CGRect(x: frontX + inset, y: y, width: width, height: lineHeight)
        context.setFillColor(rgb(60, 70, 90, opacity))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: lineHeight / 2, cornerHeight: lineHeight / 2, transform: nil))
        context.fillPath()
    }

    // The line that was found twice.
    let accentY = frontY + sheetHeight * 0.62 - gap * 4
    let accentRect = CGRect(
        x: frontX + inset,
        y: accentY,
        width: (sheetWidth - inset * 2) * 0.62,
        height: lineHeight
    )
    context.setFillColor(accent)
    context.addPath(CGPath(roundedRect: accentRect, cornerWidth: lineHeight / 2, cornerHeight: lineHeight / 2, transform: nil))
    context.fillPath()
}

/// Writes the icon out as a set of PNGs.
///
/// The icon is drawn four times as big as it is written, and then made
/// smaller, so that the edges are smooth and not stepped.
func write(directory: URL) {
    let sizes = [16, 32, 64, 128, 256, 512, 1024]

    for pixels in sizes {
        let big = pixels * scale
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let bigContext = CGContext(
            data: nil,
            width: big,
            height: big,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { continue }

        bigContext.clear(CGRect(x: 0, y: 0, width: big, height: big))
        bigContext.setAllowsAntialiasing(true)

        // The shape is not drawn to the edge of the canvas: an icon of
        // macOS has a margin around it, so that it does not touch the
        // edge of the Dock.
        let margin = CGFloat(big) * 0.055
        let inner = 1 - 2 * margin / CGFloat(big)
        bigContext.translateBy(x: margin, y: margin)
        bigContext.scaleBy(x: inner, y: inner)

        draw(bigContext, size: CGFloat(big))

        guard let bigImage = bigContext.makeImage() else { continue }

        guard let context = CGContext(
            data: nil,
            width: pixels,
            height: pixels,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { continue }

        context.interpolationQuality = .high
        context.draw(bigImage, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))

        guard let image = context.makeImage() else { continue }

        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { continue }

        try? data.write(to: directory.appendingPathComponent("icon_\(pixels).png"))
        print("wrote icon_\(pixels).png")
    }
}

// The output directory.
let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <output directory>\n".utf8))
    exit(2)
}

let directory = URL(fileURLWithPath: arguments[1])
try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

write(directory: directory)
