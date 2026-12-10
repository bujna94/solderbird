import PCBCore
import SwiftUI

/// A small top-down picture of a footprint, rendered once and cached.
struct FootprintThumbnail: View {
    let footprint: Footprint
    var size: CGFloat = 36

    var body: some View {
        Image(platform: Self.image(for: footprint, size: size))
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }

    @MainActor private static var cache: [String: PlatformImage] = [:]

    @MainActor
    static func image(for footprint: Footprint, size: CGFloat) -> PlatformImage {
        let key = "\(footprint.id)@\(size)"
        if let cached = cache[key] { return cached }
        let image = render(footprint, size: size)
        cache[key] = image
        return image
    }

    @MainActor
    private static func render(_ footprint: Footprint, size: CGFloat) -> PlatformImage {
        let pixelScale: CGFloat = 2
        let pixels = Int(size * pixelScale)
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return PlatformImage() }
        context.scaleBy(x: pixelScale, y: pixelScale)

        // Black, as new boards are.
        context.setFillColor(Theme.Board.soldermask(.black).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))

        let bounds = footprint.outline.bounds
        let padding: CGFloat = 4
        let scale = min(
            (size - 2 * padding) / max(bounds.width.millimeters, 0.1),
            (size - 2 * padding) / max(bounds.height.millimeters, 0.1)
        )
        let center = bounds.center
        let origin = CGPoint(x: size / 2 - center.x.millimeters * scale, y: size / 2 - center.y.millimeters * scale)

        var renderer = CanvasRenderer(context: context, scale: scale, origin: origin, mask: .black)
        // Holes show light, as a drilled board held up to the light does.
        renderer.holeColor = Theme.Canvas.lightBackground
        renderer.drawPart(footprint, reference: "", placement: Placement(), state: .init())

        guard let cgImage = context.makeImage() else { return PlatformImage() }
        return PlatformImage(cgImage: cgImage, points: size)
    }
}
