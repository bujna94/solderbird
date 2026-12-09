import SwiftUI
import PCBCore

/// The board's faces as pictures for the 3D view, as a real board looks:
/// solder mask, the copper under it (tracks, pours, tented vias) a shade
/// lighter, exposed pads in gold, and white silkscreen with the references.
///
/// Images are in board coordinates (Y up, the board's bounding box filling
/// the picture), so the same texture coordinates work on both faces; bottom
/// references are mirrored so they read correctly from below. Track pieces
/// a moved part left leading nowhere are drawn red and dashed, as on the
/// board view.
@MainActor
enum BoardTexture {
    struct Faces {
        let top: CGImage
        let bottom: CGImage
    }

    /// The largest side of a face, in pixels.
    static let maximumSize = 4096
    /// Pixels per millimeter, at most.
    static let maximumDensity = 24.0

    static func render(_ design: Design, fills: [ID<Zone>: PolygonSet], dead: DeadCopper = DeadCopper()) -> Faces? {
        let bounds = design.board.bounds
        guard bounds.width > .zero, bounds.height > .zero else { return nil }
        let density = min(maximumDensity, Double(maximumSize) / max(bounds.width.millimeters, bounds.height.millimeters))
        guard let top = face(.top, of: design, fills: fills, dead: dead, density: density),
              let bottom = face(.bottom, of: design, fills: fills, dead: dead, density: density)
        else { return nil }
        return Faces(top: top, bottom: bottom)
    }

    private enum Face { case top, bottom }

    private static let gold = PlatformColor(srgbRed: 0.85, green: 0.68, blue: 0.34, alpha: 1)

    /// Copper under the mask shows through a little lighter, and a little
    /// warmer, than bare laminate.
    private static func copperUnderMask(_ mask: SolderMask) -> PlatformColor {
        let base = Theme.Board.soldermask(mask)
        let copper = PlatformColor(srgbRed: 0.88, green: 0.71, blue: 0.36, alpha: 1)
        return base.blended(withFraction: mask == .white || mask == .yellow ? 0.12 : 0.18, of: copper) ?? base
    }

    private static func face(_ face: Face, of design: Design, fills: [ID<Zone>: PolygonSet], dead: DeadCopper, density: Double) -> CGImage? {
        let bounds = design.board.bounds
        let width = Int((bounds.width.millimeters * density).rounded(.up))
        let height = Int((bounds.height.millimeters * density).rounded(.up))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // A bitmap context is Y up, like the board.
        let renderer = CanvasRenderer(
            context: context,
            scale: CGFloat(density),
            origin: CGPoint(x: -bounds.min.x.millimeters * density, y: -bounds.min.y.millimeters * density)
        )
        let mask = design.board.solderMask
        let copperUnderMask = copperUnderMask(mask)
        let silkscreen = mask.hasBlackSilkscreen ? Theme.Board.blackSilkscreen : PlatformColor(srgbRed: 0.95, green: 0.95, blue: 0.92, alpha: 1)
        context.setFillColor(Theme.Board.soldermask(mask).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let stackup = design.board.stackup
        let layer = face == .top ? CopperLayer.top : CopperLayer.bottom(of: stackup)
        let side: BoardSide = face == .top ? .top : .bottom

        // Copper under the mask.
        for zone in design.zones where zone.layer == layer {
            if let fill = fills[zone.id] { renderer.drawFill(fill, color: copperUnderMask) }
        }
        for track in design.tracks where track.layer == layer && !dead.tracks.contains(track.id) {
            renderer.drawTrack(from: track.start, to: track.end, width: track.width, color: copperUnderMask)
        }
        for via in design.vias {
            context.addPath(renderer.path(.circle(center: via.position, radius: via.diameter / 2)))
            context.setFillColor(copperUnderMask.cgColor)
            context.fillPath()
        }

        // Exposed pads.
        for pad in design.padInstances() where pad.layers.contains(layer) {
            context.addPath(renderer.path(pad.contour))
            context.setFillColor(gold.cgColor)
            context.fillPath()
        }

        // A moved part's leftovers, over the pads so they show wherever
        // they run.
        for track in design.tracks where track.layer == layer && dead.tracks.contains(track.id) {
            drawBrokenTrack(track, renderer: renderer, density: density)
        }
        for via in design.vias where dead.vias.contains(via.id) {
            drawBrokenVia(via, renderer: renderer, density: density)
        }

        // Silkscreen and references.
        for part in design.parts where part.placement.side == side {
            guard let footprint = design.footprint(of: part) else { continue }
            for graphic in footprint.graphics where graphic.layer == .silkscreen {
                renderer.stroke(graphic, placement: part.placement, color: silkscreen)
            }
            if let bounds = design.courtyard(of: part)?.bounds {
                drawReference(part.reference, in: bounds, mirrored: face == .bottom, color: silkscreen, renderer: renderer, density: density)
            }
        }
        // Board text; bottom text is already mirrored, to read from below.
        for text in design.texts where text.side == side {
            renderer.drawText(text, color: silkscreen)
        }
        return context.makeImage()
    }

    /// Red dashes on a dark ghost of the track, at least a few pixels wide so
    /// thin tracks read from afar.
    private static func drawBrokenTrack(_ track: Track, renderer: CanvasRenderer, density: Double) {
        let context = renderer.context
        let width = max(track.width.millimeters * density, 3)
        let path = CGMutablePath()
        path.move(to: renderer.map(track.start))
        path.addLine(to: renderer.map(track.end))
        context.saveGState()
        context.setLineCap(.butt)
        context.addPath(path)
        context.setStrokeColor(PlatformColor(srgbRed: 0.12, green: 0.02, blue: 0.06, alpha: 0.55).cgColor)
        context.setLineWidth(width)
        context.strokePath()
        context.addPath(path)
        context.setLineDash(phase: 0, lengths: [width * 1.8, width * 1.2])
        context.setStrokeColor(Theme.Canvas.broken.cgColor)
        context.setLineWidth(width * 0.8)
        context.strokePath()
        context.restoreGState()
    }

    private static func drawBrokenVia(_ via: Via, renderer: CanvasRenderer, density: Double) {
        let context = renderer.context
        let center = renderer.map(via.position)
        let line = max(via.diameter.millimeters * density * 0.15, 2)
        let radius = via.diameter.millimeters * density / 2 + line
        context.saveGState()
        context.setLineDash(phase: 0, lengths: [line * 2, line * 1.5])
        context.setStrokeColor(Theme.Canvas.broken.cgColor)
        context.setLineWidth(line)
        context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.restoreGState()
    }

    /// Silkscreen-sized text (about 1 mm high, smaller to fit small parts)
    /// in the middle of the part.
    private static func drawReference(_ reference: String, in bounds: Rect, mirrored: Bool, color: PlatformColor, renderer: CanvasRenderer, density: Double) {
        let heightMM = min(1.2, bounds.height.millimeters * 0.45, bounds.width.millimeters / Double(max(reference.count, 2)) * 1.4)
        guard heightMM >= 0.5 else { return }
        let style = CanvasText.Style(size: CGFloat(heightMM * density * 1.25), weight: .bold, color: color.cgColor)
        let center = renderer.map(bounds.center)
        let context = renderer.context
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        if mirrored { context.scaleBy(x: -1, y: 1) }
        CanvasText.draw(reference, style, centeredAt: .zero, in: context)
        context.restoreGState()
    }
}
