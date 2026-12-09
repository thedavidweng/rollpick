import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum IconError: Error {
    case invalidArguments
    case bitmapUnavailable
    case gradientUnavailable
    case destinationUnavailable
    case writeFailed
}

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: red, green: green, blue: blue, alpha: alpha)
}

func polar(_ center: CGPoint, radius: CGFloat, degrees: CGFloat) -> CGPoint {
    let radians = degrees * .pi / 180
    return CGPoint(
        x: center.x + cos(radians) * radius,
        y: center.y + sin(radians) * radius
    )
}

func roundedRectPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func drawIcon(pixels: Int) throws -> CGImage {
    let size = CGFloat(pixels)
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: bitmapInfo
    ) else {
        throw IconError.bitmapUnavailable
    }

    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)

    let unit = size / 1024
    let iconRect = CGRect(x: 72 * unit, y: 72 * unit, width: 880 * unit, height: 880 * unit)
    let iconPath = roundedRectPath(iconRect, radius: 205 * unit)

    context.saveGState()
    context.addPath(iconPath)
    context.clip()
    guard let background = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            color(0.105, 0.145, 0.180),
            color(0.035, 0.055, 0.080),
        ] as CFArray,
        locations: [0, 1]
    ) else {
        throw IconError.gradientUnavailable
    }
    context.drawLinearGradient(
        background,
        start: CGPoint(x: iconRect.minX, y: iconRect.maxY),
        end: CGPoint(x: iconRect.maxX, y: iconRect.minY),
        options: []
    )

    context.setFillColor(color(1, 1, 1, 0.035))
    for row in 0..<2 {
        for column in 0..<3 {
            let tile = CGRect(
                x: iconRect.minX + (92 + CGFloat(column) * 92) * unit,
                y: iconRect.minY + (610 - CGFloat(row) * 106) * unit,
                width: 66 * unit,
                height: 76 * unit
            )
            context.addPath(roundedRectPath(tile, radius: 13 * unit))
            context.fillPath()
        }
    }
    context.restoreGState()

    context.addPath(iconPath)
    context.setStrokeColor(color(1, 1, 1, 0.12))
    context.setLineWidth(max(1, 7 * unit))
    context.strokePath()

    let center = CGPoint(x: size * 0.5, y: size * 0.535)
    let ringRadius = size * 0.275
    let amber = color(0.965, 0.610, 0.115)
    let amberLight = color(1.0, 0.760, 0.300)

    context.setStrokeColor(amber)
    context.setLineWidth(max(1.25, size * 0.038))
    context.strokeEllipse(in: CGRect(
        x: center.x - ringRadius,
        y: center.y - ringRadius,
        width: ringRadius * 2,
        height: ringRadius * 2
    ))

    context.setLineCap(.round)
    for index in 0..<6 {
        let angle = CGFloat(index) * 60
        let start = polar(center, radius: ringRadius * 0.90, degrees: angle)
        let end = polar(center, radius: ringRadius * 0.40, degrees: angle + 43)
        context.setStrokeColor(index % 2 == 0 ? amberLight : amber)
        context.setLineWidth(max(1.25, size * 0.043))
        context.beginPath()
        context.move(to: start)
        context.addLine(to: end)
        context.strokePath()
    }

    context.setFillColor(color(0.040, 0.060, 0.085))
    context.fillEllipse(in: CGRect(
        x: center.x - ringRadius * 0.27,
        y: center.y - ringRadius * 0.27,
        width: ringRadius * 0.54,
        height: ringRadius * 0.54
    ))

    let badgeRadius = size * 0.100
    let badgeCenter = CGPoint(x: size * 0.705, y: size * 0.325)
    guard let badgeGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            color(0.070, 0.730, 0.450),
            color(0.020, 0.500, 0.330),
        ] as CFArray,
        locations: [0, 1]
    ) else {
        throw IconError.gradientUnavailable
    }
    context.saveGState()
    context.beginPath()
    context.addEllipse(in: CGRect(
        x: badgeCenter.x - badgeRadius,
        y: badgeCenter.y - badgeRadius,
        width: badgeRadius * 2,
        height: badgeRadius * 2
    ))
    context.clip()
    context.drawLinearGradient(
        badgeGradient,
        start: CGPoint(x: badgeCenter.x - badgeRadius, y: badgeCenter.y + badgeRadius),
        end: CGPoint(x: badgeCenter.x + badgeRadius, y: badgeCenter.y - badgeRadius),
        options: []
    )
    context.restoreGState()

    context.setStrokeColor(color(1, 1, 1, 0.97))
    context.setLineWidth(max(1.5, size * 0.031))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.beginPath()
    context.move(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.43, y: badgeCenter.y - badgeRadius * 0.02))
    context.addLine(to: CGPoint(x: badgeCenter.x - badgeRadius * 0.11, y: badgeCenter.y - badgeRadius * 0.34))
    context.addLine(to: CGPoint(x: badgeCenter.x + badgeRadius * 0.48, y: badgeCenter.y + badgeRadius * 0.31))
    context.strokePath()

    guard let image = context.makeImage() else {
        throw IconError.bitmapUnavailable
    }
    return image
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else {
        throw IconError.destinationUnavailable
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        throw IconError.writeFailed
    }
}

guard CommandLine.arguments.count == 2 else {
    throw IconError.invalidArguments
}

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

let outputs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (name, pixels) in outputs {
    try writePNG(try drawIcon(pixels: pixels), to: outputDirectory.appendingPathComponent(name))
}
