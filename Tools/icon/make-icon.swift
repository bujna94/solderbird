// Draws the app icon and writes every size the asset catalog needs.
// Usage: swift Tools/icon/make-icon.swift App/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit
import CoreGraphics
import ImageIO

let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// The Solderbird mark (Solderbird pink, transparent), drawn white on the icon.
let bird: CGImage = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "solderbird.png")
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    return CGImageSourceCreateImageAtIndex(source, 0, nil)!
}()

func drawIcon(in context: CGContext, size: CGFloat) {
    let scale = size / 1024
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high

    // macOS icon grid: an 824 pt rounded square centred in 1024, with a soft shadow.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.3))
    context.addPath(shape)
    context.setFillColor(color(0xF12275))
    context.fillPath()
    context.restoreGState()

    // Solid Solderbird pink (filled above, with the shadow), no gradient.
    context.saveGState()
    context.addPath(shape)
    context.clip()

    // The bird, white, centred.
    let width: CGFloat = 640
    let height = width * CGFloat(bird.height) / CGFloat(bird.width)
    let rect = CGRect(x: 512 - width / 2, y: 512 - height / 2, width: width, height: height)
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0x7E0D3C, 0.35))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    context.draw(bird, in: rect)
    context.setBlendMode(.sourceIn)
    context.setFillColor(color(0xFFFFFF))
    context.fill(rect)
    context.endTransparencyLayer()
    context.restoreGState()
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        drawIcon(in: context, size: CGFloat(pixels))
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let data = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
        try! data.write(to: output.appending(path: name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys]).write(to: output.appending(path: "Contents.json"))
print("Wrote \(images.count) icon images")
