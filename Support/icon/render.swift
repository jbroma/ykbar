// Renders Support/AppIcon.icns and docs/images/icon.png (1024 px master).
// Run from the repo root with `make icon`.
import AppKit
import CoreImage
import SwiftUI

let size = 1024
let frame = CGRect(x: 0, y: 0, width: size, height: size)
let ci = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

func hex(_ value: Int, _ alpha: CGFloat = 1) -> CGColor {
    rgb(
        CGFloat((value >> 16) & 255) / 255,
        CGFloat((value >> 8) & 255) / 255,
        CGFloat(value & 255) / 255,
        alpha
    )
}

func squircle(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath
}

func circle(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r), transform: nil)
}

func makeBitmap(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    return ctx.makeImage()!
}

func makeMask(_ draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    ctx.setFillColor(gray: 0, alpha: 1)
    ctx.fill(frame)
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(gray: 1, alpha: 1)
    draw(ctx)
    return ctx.makeImage()!
}

func blur(_ image: CGImage, _ sigma: CGFloat) -> CIImage {
    CIImage(cgImage: image)
        .clampedToExtent()
        .applyingGaussianBlur(sigma: sigma)
        .cropped(to: frame)
}

func threshold(_ field: CIImage, _ t: CGFloat, _ k: CGFloat = 40) -> CIImage {
    let bias = 0.5 - t * k
    return field.applyingFilter(
        "CIColorMatrix",
        parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
            "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
        ]
    ).applyingFilter("CIColorClamp")
}

func grayImage(_ image: CIImage) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
    )!
    ctx.draw(ci.createCGImage(image, from: frame)!, in: frame)
    return ctx.makeImage()!
}

func rgbaImage(_ image: CIImage) -> CGImage {
    ci.createCGImage(image, from: frame, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
}

func put(_ ctx: CGContext, _ image: CGImage, in rect: CGRect = frame) {
    ctx.saveGState()
    ctx.translateBy(x: rect.minX, y: rect.maxY)
    ctx.scaleBy(x: 1, y: -1)
    ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
    ctx.restoreGState()
}

func clipped(_ ctx: CGContext, to mask: CGImage, offset: CGPoint = .zero, _ draw: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: offset.x, y: CGFloat(size) + offset.y)
    ctx.scaleBy(x: 1, y: -1)
    ctx.clip(to: frame, mask: mask)
    ctx.scaleBy(x: 1, y: -1)
    ctx.translateBy(x: -offset.x, y: -CGFloat(size) - offset.y)
    draw()
    ctx.restoreGState()
}

func linearGradient(_ ctx: CGContext, _ colors: [CGColor], _ stops: [CGFloat], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: stops)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func radialGlow(_ ctx: CGContext, _ color: CGColor, at center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: nil, colors: [color, color.copy(alpha: 0)!] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

let tile = squircle(CGRect(x: 100, y: 100, width: 824, height: 824), 185)
let center = CGPoint(x: 512, y: 512)

let backdrop = makeBitmap { ctx in
    linearGradient(
        ctx,
        [hex(0x0B2B23), hex(0x0E5E48), hex(0x28A76E)],
        [0, 0.52, 1],
        from: CGPoint(x: 140, y: 120),
        to: CGPoint(x: 880, y: 900)
    )
    radialGlow(ctx, hex(0x6FF2B3, 0.45), at: CGPoint(x: 240, y: 200), radius: 420)
    radialGlow(ctx, hex(0xD6B44C, 0.35), at: CGPoint(x: 780, y: 820), radius: 420)
    radialGlow(ctx, hex(0x23C792, 0.40), at: center, radius: 340)
}

let iconImage = makeBitmap { ctx in
    // Soft elevation shadow for tile
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.36))
    ctx.addPath(tile)
    ctx.setFillColor(hex(0x0E5E48))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.addPath(tile)
    ctx.clip()
    put(ctx, backdrop)

    // Top-left sheen on the tile
    linearGradient(
        ctx,
        [rgb(1, 1, 1, 0.16), rgb(1, 1, 1, 0)],
        [0, 1],
        from: CGPoint(x: 100, y: 100),
        to: CGPoint(x: 560, y: 580)
    )

    // Subtle concentric pulse rings evoking the YubiKey touch sensor
    for (radius, alpha, width): (CGFloat, CGFloat, CGFloat) in [(325, 0.16, 10), (262, 0.28, 12)] {
        ctx.saveGState()
        ctx.addPath(circle(center.x, center.y, radius))
        ctx.setStrokeColor(hex(0xC9FFE6, alpha))
        ctx.setLineWidth(width)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Translucent Liquid Glass medallion
    let glassShape = makeMask { c in
        c.addPath(circle(center.x, center.y, 212))
        c.fillPath()
    }
    let field = blur(glassShape, 9)
    let inside = grayImage(threshold(field, 0.5))
    let rim = grayImage(
        threshold(field, 0.5).applyingFilter(
            "CIDifferenceBlendMode",
            parameters: ["inputBackgroundImage": threshold(field, 0.82)]
        )
    )

    clipped(ctx, to: grayImage(blur(glassShape, 28)), offset: CGPoint(x: 0, y: 24)) {
        ctx.setFillColor(rgb(0.01, 0.12, 0.08, 0.55))
        ctx.fill(frame)
    }

    clipped(ctx, to: inside) {
        let zoom: CGFloat = 1.12
        put(
            ctx,
            rgbaImage(blur(backdrop, 18)),
            in: frame.insetBy(dx: -CGFloat(size) * (zoom - 1) / 2, dy: -CGFloat(size) * (zoom - 1) / 2)
        )
        ctx.setFillColor(rgb(1, 1, 1, 0.14))
        ctx.fill(frame)
        linearGradient(
            ctx,
            [rgb(1, 1, 1, 0.34), rgb(1, 1, 1, 0.03), rgb(1, 1, 1, 0.14)],
            [0, 0.5, 1],
            from: CGPoint(x: 300, y: 280),
            to: CGPoint(x: 720, y: 740)
        )
    }

    clipped(ctx, to: rim) {
        linearGradient(
            ctx,
            [rgb(1, 1, 1, 0.85), rgb(1, 1, 1, 0.15), hex(0xA6FFD4, 0.7)],
            [0, 0.48, 1],
            from: CGPoint(x: 320, y: 300),
            to: CGPoint(x: 710, y: 720)
        )
    }

    // Gold capacitive touch ring inside the medallion
    ctx.saveGState()
    ctx.addPath(circle(center.x, center.y, 154))
    ctx.setStrokeColor(hex(0xF6C957, 0.92))
    ctx.setLineWidth(20)
    ctx.strokePath()
    ctx.restoreGState()

    // Crisp key symbol in the center, preserving natural aspect ratio
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: 150, weight: .semibold)
    if let symbol = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(symbolConfig)
    {
        let natural = symbol.size
        let maxSide: CGFloat = 176
        let scale = min(maxSide / max(natural.width, 1), maxSide / max(natural.height, 1))
        let drawSize = CGSize(width: natural.width * scale, height: natural.height * scale)
        let target = CGRect(
            x: center.x - drawSize.width / 2,
            y: center.y - drawSize.height / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        let tinted = NSImage(size: drawSize, flipped: false) { bounds in
            symbol.draw(in: bounds)
            NSColor.white.set()
            bounds.fill(using: .sourceAtop)
            return true
        }
        if let cg = tinted.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: rgb(0, 0, 0, 0.32))
            put(ctx, cg, in: target)
            ctx.restoreGState()
        }
    }
}

func writePNG(_ image: CGImage, to url: URL, pixelSize: Int) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    NSImage(cgImage: image, size: NSSize(width: pixelSize, height: pixelSize))
        .draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()
    let data = rep.representation(using: .png, properties: [:])!
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! data.write(to: url)
}

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
writePNG(iconImage, to: cwd.appendingPathComponent("docs/images/icon.png"), pixelSize: 1024)

let iconset = cwd.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

let sizes: [(String, Int)] = [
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
for (name, px) in sizes {
    writePNG(iconImage, to: iconset.appendingPathComponent(name), pixelSize: px)
}

let icnsURL = cwd.appendingPathComponent("Support/AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconset.path, "-o", icnsURL.path]
try! proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed\n", stderr)
    exit(1)
}
try? FileManager.default.removeItem(at: iconset)
print("Rendered \(icnsURL.path) and docs/images/icon.png")
