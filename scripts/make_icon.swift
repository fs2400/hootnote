// Renders Hootnote's icons from the logo artwork, Resources/HootnoteLogo.png
// (the owl on a chartreuse triangle, transparent background):
//   <out>/AppIcon.iconset/*.png  the logo on a white macOS tile (app icon)
//   <out>/MenuBarOwl.png         the owl's dark linework as a 36x36 template for the menu bar
// Run from the repository root: swift scripts/make_icon.swift <out>
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

let logoPath = "Resources/HootnoteLogo.png"
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: logoPath) as CFURL, nil),
      let logo = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fatalError("Couldn't read \(logoPath). Run this from the repository root.")
}

/// Draws the icon in a 1024-point space with y pointing up (Core Graphics' own).
func drawIcon(_ c: CGContext) {
    // The standard macOS tile: 824 points with 100-point margins.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.22))
    c.addPath(tilePath)
    c.setFillColor(color(0xFFFFFF))
    c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(tilePath)
    c.clip()
    // White with the faintest warm fall-off toward the bottom, so the tile holds its edge on white.
    let paper = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                           colors: [color(0xFFFFFF), color(0xF4F2EC)] as CFArray, locations: [0.45, 1])!
    c.drawLinearGradient(paper, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // The artwork, fitted inside the tile and nudged a little right so the owl, not the triangle, sits centred.
    let width: CGFloat = 690
    let height = width * CGFloat(logo.height) / CGFloat(logo.width)
    let art = CGRect(x: 512 - width / 2 + 8, y: 512 - height / 2 - 10, width: width, height: height)
    c.interpolationQuality = .high
    c.draw(logo, in: art)
    c.restoreGState()

    // A hairline so the white tile doesn't dissolve into a white Finder window.
    c.addPath(tilePath)
    c.setStrokeColor(color(0x000000, 0.08))
    c.setLineWidth(2)
    c.strokePath()
}

func bitmap(px: Int) -> (NSBitmapImageRep, NSGraphicsContext) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return (rep, NSGraphicsContext(bitmapImageRep: rep)!)
}

func renderIcon(px: Int) -> NSBitmapImageRep {
    let (rep, ctx) = bitmap(px: px)
    let c = ctx.cgContext
    let s = CGFloat(px) / 1024
    c.scaleBy(x: s, y: s)
    drawIcon(c)
    ctx.flushGraphics()
    return rep
}

/// Menu bar: the owl's own dark linework (outline, head, wing, eyes) without the triangle or the cream,
/// fitted to a square and scaled down as a black template.
func renderMenuBar(px: Int) -> NSBitmapImageRep {
    let w = logo.width, h = logo.height
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    pixels.withUnsafeMutableBytes { buffer in
        let read = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                             space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        read.draw(logo, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    // Rows run top to bottom in memory. Keep opaque, dark, non-chartreuse pixels as solid black.
    var ink = [UInt8](repeating: 0, count: w * h * 4)
    var minX = w, minY = h, maxX = 0, maxY = 0
    for y in 0..<h {
        for x in 0..<w {
            let i = (y * w + x) * 4
            let a = Double(pixels[i + 3])
            guard a > 128 else { continue }
            let r = Double(pixels[i]) * 255 / a, g = Double(pixels[i + 1]) * 255 / a, b = Double(pixels[i + 2]) * 255 / a
            let chartreuse = abs(r - 233) < 60 && abs(g - 255) < 50 && b < 140
            guard !chartreuse, 0.299 * r + 0.587 * g + 0.114 * b < 110 else { continue }
            ink[i + 3] = 255
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    let provider = CGDataProvider(data: Data(ink) as CFData)!
    let mask = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: sRGB,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    var owl = mask.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))!
    // Halve in steps: one big reduction skips pixels and loses the thin face lines.
    while max(owl.width, owl.height) > px * 2 {
        let half = CGContext(data: nil, width: (owl.width + 1) / 2, height: (owl.height + 1) / 2, bitsPerComponent: 8,
                             bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        half.interpolationQuality = .high
        half.draw(owl, in: CGRect(x: 0, y: 0, width: half.width, height: half.height))
        owl = half.makeImage()!
    }

    let (rep, ctx) = bitmap(px: px)
    let c = ctx.cgContext
    let side = CGFloat(px) * 0.96
    let scale = side / CGFloat(max(owl.width, owl.height))
    let size = CGSize(width: CGFloat(owl.width) * scale, height: CGFloat(owl.height) * scale)
    c.interpolationQuality = .high
    c.draw(owl, in: CGRect(x: (CGFloat(px) - size.width) / 2, y: (CGFloat(px) - size.height) / 2, width: size.width, height: size.height))
    ctx.flushGraphics()
    return rep
}

let out = CommandLine.arguments[1]
let iconset = "\(out)/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: iconset, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! renderIcon(px: px).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(iconset)/icon_\(name).png"))
}
try! renderMenuBar(px: 36).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/MenuBarOwl.png"))
