// Draws panki's app icon into the asset catalog.
// Usage: swift scripts/make-icon.swift
import AppKit

let output = URL(fileURLWithPath: "Panki/Assets.xcassets/AppIcon.appiconset")

func draw(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    let scale = CGFloat(size) / 1024
    context.scaleBy(x: scale, y: scale)

    // Background: the standard macOS icon shape, inset on a 1024 canvas.
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = CGPath(roundedRect: plate, cornerWidth: 185, cornerHeight: 185, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: CGColor(gray: 0, alpha: 0.3))
    context.addPath(platePath)
    context.setFillColor(CGColor(red: 0.31, green: 0.27, blue: 0.9, alpha: 1))
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [CGColor(red: 0.45, green: 0.42, blue: 1, alpha: 1), CGColor(red: 0.27, green: 0.2, blue: 0.82, alpha: 1)] as CFArray,
        locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    context.restoreGState()

    // Two cards, the back one tilted.
    func card(rotation: CGFloat, alpha: CGFloat, lines: Bool) {
        context.saveGState()
        context.translateBy(x: 512, y: 500)
        context.rotate(by: rotation)
        let rect = CGRect(x: -235, y: -165, width: 470, height: 330)
        context.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: CGColor(gray: 0, alpha: 0.25))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 44, cornerHeight: 44, transform: nil))
        context.setFillColor(CGColor(gray: 1, alpha: alpha))
        context.fillPath()
        if lines {
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setFillColor(CGColor(red: 0.31, green: 0.27, blue: 0.9, alpha: 1))
            context.addPath(CGPath(roundedRect: CGRect(x: -165, y: 50, width: 250, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil))
            context.fillPath()
            context.setFillColor(CGColor(gray: 0.82, alpha: 1))
            context.fill(CGRect(x: -165, y: -6, width: 330, height: 8))
            context.addPath(CGPath(roundedRect: CGRect(x: -165, y: -84, width: 330, height: 34), cornerWidth: 17, cornerHeight: 17, transform: nil))
            context.fillPath()
        }
        context.restoreGState()
    }
    card(rotation: 0.16, alpha: 0.55, lines: false)
    card(rotation: -0.05, alpha: 1, lines: true)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (points, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for scale in scales {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try draw(size: points * scale).write(to: output.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icons")
