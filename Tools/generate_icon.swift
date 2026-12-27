// Draws the 1024x1024 app icon: blue squircle with up/down transfer arrows.
// Usage: swift Tools/generate_icon.swift <out.png>
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon-1024.png"
let size = 1024
let space = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("cannot create context")
}

let full = CGRect(x: 0, y: 0, width: size, height: size)

// Background squircle (macOS grid: ~100 px margin, 824x824 card, radius ~190).
let card = full.insetBy(dx: 100, dy: 100)
let cardPath = CGPath(roundedRect: card, cornerWidth: 190, cornerHeight: 190, transform: nil)
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()
let colors = [
    CGColor(red: 0.07, green: 0.30, blue: 0.62, alpha: 1),
    CGColor(red: 0.11, green: 0.55, blue: 0.92, alpha: 1)
] as CFArray
if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(size)), end: CGPoint(x: CGFloat(size), y: 0), options: [])
}
ctx.restoreGState()

// Subtle top highlight glow.
ctx.saveGState()
ctx.addPath(cardPath)
ctx.clip()
let glow = CGGradient(colorsSpace: space,
                      colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 0.22), CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray,
                      locations: [0, 1])
if let glow {
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 820), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 820), endRadius: 520, options: [])
}
ctx.restoreGState()

// Arrows: up arrow on the left, down arrow on the right (SFTP transfer), mirrored around y = 512.
func drawArrow(up: Bool, centerX: CGFloat) {
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    let stemWidth: CGFloat = 78
    let headWidth: CGFloat = 190
    let headHeight: CGFloat = 150

    if up {
        let stem = CGRect(x: centerX - stemWidth / 2, y: 380, width: stemWidth, height: 260)
        ctx.addPath(CGPath(roundedRect: stem, cornerWidth: 20, cornerHeight: 20, transform: nil))
        ctx.fillPath()
        ctx.move(to: CGPoint(x: centerX - headWidth / 2, y: 640))
        ctx.addLine(to: CGPoint(x: centerX, y: 640 + headHeight))
        ctx.addLine(to: CGPoint(x: centerX + headWidth / 2, y: 640))
        ctx.closePath()
        ctx.fillPath()
    } else {
        let stem = CGRect(x: centerX - stemWidth / 2, y: 384, width: stemWidth, height: 260)
        ctx.addPath(CGPath(roundedRect: stem, cornerWidth: 20, cornerHeight: 20, transform: nil))
        ctx.fillPath()
        ctx.move(to: CGPoint(x: centerX - headWidth / 2, y: 384))
        ctx.addLine(to: CGPoint(x: centerX, y: 384 - headHeight))
        ctx.addLine(to: CGPoint(x: centerX + headWidth / 2, y: 384))
        ctx.closePath()
        ctx.fillPath()
    }
}

drawArrow(up: true, centerX: 512 - 150)
drawArrow(up: false, centerX: 512 + 150)

guard let image = ctx.makeImage() else { fatalError("no image") }
let url = URL(fileURLWithPath: output)
guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
    fatalError("cannot create destination")
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("cannot write png") }
print("wrote \(output)")