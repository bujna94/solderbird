import CoreGraphics
import PCBCore

/// Draws boards and footprints into a Core Graphics context at a given zoom.
/// Shared by the canvas and anything else that needs a 2D picture of a board,
/// such as library thumbnails.
@MainActor
struct CanvasRenderer {
    struct PartState {
        var selected = false
        var hovered = false
        var problem = false
        var locked = false
    }

    let context: CGContext
    /// Points per millimeter.
    let scale: CGFloat
    /// Where board coordinate (0, 0) sits in the context.
    let origin: CGPoint
    /// The board's mask, which sets the silkscreen color.
    var mask = SolderMask.green
    /// What shows through drilled holes: the canvas behind the board.
    var holeColor = Theme.Canvas.background

    /// Arcs are split finely enough to look smooth at the current zoom.
    private var tolerance: Length { .mm(0.25 / scale) }

    func map(_ point: Point) -> CGPoint {
        CGPoint(x: origin.x + point.x.millimeters * scale, y: origin.y + point.y.millimeters * scale)
    }

    func path(_ contour: Contour) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: contour.flattened(tolerance: tolerance).map(map))
        path.closeSubpath()
        return path
    }

    private func width(_ length: Length, minimum: CGFloat = 0.5) -> CGFloat {
        max(length.millimeters * scale, minimum)
    }

    // MARK: - Board

    func drawBoard(_ board: Board) {
        let outline = path(board.outline.contour)
        let shape = CGMutablePath()
        shape.addPath(outline)
        for cutout in board.cutouts {
            shape.addPath(path(cutout))
        }
        for hole in board.holes {
            shape.addPath(path(.circle(center: hole.position, radius: hole.diameter / 2)))
        }

        // Soft shadow lifts the board off the canvas.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 14, color: PlatformColor.black.withAlphaComponent(0.35).cgColor)
        context.addPath(shape)
        context.setFillColor(Theme.Board.soldermask(board.solderMask).cgColor)
        context.fillPath(using: .evenOdd)
        context.restoreGState()

        drawGrid(clippedTo: shape, bounds: board.bounds)

        context.addPath(shape)
        context.setStrokeColor(Theme.Board.edge.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(1)
        context.strokePath()

        for hole in board.holes {
            if hole.plated {
                context.addPath(path(.circle(center: hole.position, radius: hole.diameter / 2 + .mm(0.6))))
                context.addPath(path(.circle(center: hole.position, radius: hole.diameter / 2)))
                context.setFillColor(Theme.Board.copper.cgColor)
                context.fillPath(using: .evenOdd)
            }
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [3, 3])
            context.addPath(path(.circle(center: hole.position, radius: hole.keepoutDiameter / 2)))
            context.setStrokeColor(Theme.Board.keepout.cgColor)
            context.setLineWidth(1)
            context.strokePath()
            context.restoreGState()
        }
    }

    /// A picked mounting hole: ringed in the selection color.
    func drawSelectedHole(_ hole: MountingHole) {
        context.saveGState()
        context.addPath(path(.circle(center: hole.position, radius: hole.diameter / 2 + .mm(0.6))))
        context.setFillColor(Theme.Canvas.selection.withAlphaComponent(0.25).cgColor)
        context.setStrokeColor(Theme.Canvas.selection.cgColor)
        context.setLineWidth(2.5)
        context.drawPath(using: .fillStroke)
        context.restoreGState()
    }

    /// Dots every grid step on the board, coarser when zoomed out so they never
    /// get denser than about 12 points apart.
    private func drawGrid(clippedTo shape: CGPath, bounds: Rect) {
        let steps: [Double] = [0.5, 1, 2.5, 5, 10, 25, 50]
        guard let step = steps.first(where: { $0 * scale >= 12 }) else { return }
        context.saveGState()
        context.addPath(shape)
        context.clip(using: .evenOdd)
        context.setFillColor(Theme.Board.grid.cgColor)
        let dot: CGFloat = scale * step >= 30 ? 1.6 : 1.2
        var x = (bounds.min.x.millimeters / step).rounded(.up) * step
        while x <= bounds.max.x.millimeters {
            var y = (bounds.min.y.millimeters / step).rounded(.up) * step
            while y <= bounds.max.y.millimeters {
                let center = map(.mm(x, y))
                context.fillEllipse(in: CGRect(x: center.x - dot / 2, y: center.y - dot / 2, width: dot, height: dot))
                y += step
            }
            x += step
        }
        context.restoreGState()
    }

    // MARK: - Parts

    /// `name` is the part's name as it's printed, beside it. A part
    /// without one (no room for it) shows its name inside while it's
    /// pointed at or selected, so it can still be told apart.
    func drawPart(_ footprint: Footprint, reference: String, placement: Placement, state: PartState, name: BoardText? = nil) {
        let isBottom = placement.side == .bottom
        let courtyard = footprint.outline.transformed(by: placement)

        if state.problem {
            context.addPath(path(courtyard))
            context.setFillColor(Theme.Canvas.problem.withAlphaComponent(0.18).cgColor)
            context.fillPath()
        }

        if footprint.pads.isEmpty && footprint.graphics.isEmpty {
            // A placeholder for a part not in the library: a dashed body.
            context.saveGState()
            context.addPath(path(courtyard))
            context.setFillColor(PlatformColor.white.withAlphaComponent(0.06).cgColor)
            context.fillPath()
            context.addPath(path(courtyard))
            context.setLineDash(phase: 0, lengths: [5, 4])
            context.setStrokeColor(PlatformColor.white.withAlphaComponent(0.55).cgColor)
            context.setLineWidth(1.2)
            context.strokePath()
            context.restoreGState()
        }

        drawKeepouts(footprint, placement: placement)

        for graphic in footprint.graphics where graphic.layer == .fabrication {
            stroke(graphic, placement: placement, color: Theme.Board.fabrication)
        }

        for pad in footprint.pads {
            let copper = isBottom ? Theme.Board.copperBottom : Theme.Board.copperTop
            if pad.kind.hasCopper {
                context.addPath(path(pad.contour.transformed(by: placement)))
                context.setFillColor(copper.cgColor)
                context.fillPath()
            }
            if let drill = pad.drill, let drillCenter = pad.drillCenter {
                let center = placement.apply(to: drillCenter)
                let size = min(drill.size.width, drill.size.height)
                context.addPath(path(.circle(center: center, radius: size / 2)))
                context.setFillColor(holeColor.cgColor)
                context.fillPath()
            }
        }

        let silkscreen = silkscreenColor(placement.side)
        for graphic in footprint.graphics where graphic.layer == .silkscreen {
            stroke(graphic, placement: placement, color: silkscreen)
        }

        if state.selected || state.hovered || state.problem {
            let color: PlatformColor = state.problem ? Theme.Canvas.problem : state.selected ? Theme.Canvas.selection : Theme.Board.courtyard
            context.addPath(path(courtyard))
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(state.selected ? 1.5 : 1)
            if state.selected {
                context.setFillColor(color.withAlphaComponent(0.10).cgColor)
                context.drawPath(using: .fillStroke)
            } else {
                context.strokePath()
            }
        }

        if let name {
            drawText(name, color: silkscreen)
        }
        let showsInside = name == nil && (state.selected || state.hovered)
        if showsInside || state.locked {
            drawReference(showsInside ? reference : "", in: courtyard.bounds, locked: state.locked, dimmed: isBottom)
        }
    }

    /// The footprint's keep-out areas (an RF module's antenna area), as
    /// KiCad shows rule areas: a light outline, hatched inside. The hatch
    /// keeps its spacing on screen at any zoom.
    func drawKeepouts(_ footprint: Footprint, placement: Placement) {
        for keepout in footprint.keepouts where keepout.outline.count >= 3 {
            let outline = path(keepout.contour(placedBy: placement))
            let box = outline.boundingBox
            context.saveGState()
            context.addPath(outline)
            context.clip()
            let hatch = CGMutablePath()
            let spacing: CGFloat = 7
            var x = box.minX - box.height
            while x < box.maxX {
                hatch.move(to: CGPoint(x: x, y: box.minY))
                hatch.addLine(to: CGPoint(x: x + box.height, y: box.maxY))
                x += spacing
            }
            context.addPath(hatch)
            context.setStrokeColor(Theme.Board.keepout.withAlphaComponent(0.3).cgColor)
            context.setLineWidth(1)
            context.strokePath()
            context.restoreGState()

            context.addPath(outline)
            context.setStrokeColor(Theme.Board.keepout.withAlphaComponent(0.7).cgColor)
            context.setLineWidth(1)
            context.strokePath()
        }
    }

    func stroke(_ graphic: FootprintGraphic, placement: Placement, color: PlatformColor) {
        let path = CGMutablePath()
        switch graphic.shape {
        case .line(let from, let to):
            path.move(to: map(placement.apply(to: from)))
            path.addLine(to: map(placement.apply(to: to)))
        case .arc(let center, let from, let to, let clockwise):
            let arc = Contour(start: from, segments: [.arc(center: center, to: to, clockwise: clockwise)])
            path.addLines(between: arc.transformed(by: placement).flattened(tolerance: tolerance).map(map) + [map(placement.apply(to: to))])
        case .circle(let center, let radius):
            path.addPath(self.path(Contour.circle(center: center, radius: radius).transformed(by: placement)))
        case .polygon(let points):
            path.addLines(between: points.map { map(placement.apply(to: $0)) })
            path.closeSubpath()
        }
        context.addPath(path)
        if graphic.filled {
            context.setFillColor(color.cgColor)
            context.fillPath()
        } else {
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width(graphic.strokeWidth))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.strokePath()
        }
    }

    /// The color silkscreen on `side` is drawn in, as seen from the top.
    func silkscreenColor(_ side: BoardSide) -> PlatformColor {
        side == .bottom ? Theme.Board.silkscreenBottom : mask.hasBlackSilkscreen ? Theme.Board.blackSilkscreen : Theme.Board.silkscreen
    }

    // MARK: - Text

    /// Board text as it's printed: the stroke font's lines with a round
    /// pen, moved by `offset` while it's dragged. Selected or hovered text
    /// is outlined, as a part's courtyard is.
    func drawText(_ text: BoardText, color: PlatformColor, offset: Point = .zero, selected: Bool = false, hovered: Bool = false) {
        let path = CGMutablePath()
        for line in text.strokes {
            guard let first = line.first else { continue }
            path.move(to: map(first + offset))
            for point in line.dropFirst() { path.addLine(to: map(point + offset)) }
        }
        context.saveGState()
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width(text.strokeWidth))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        context.restoreGState()

        guard selected || hovered else { return }
        let box = text.outline.transformed(by: Placement(position: offset))
        context.addPath(self.path(box))
        let outline: PlatformColor = selected ? Theme.Canvas.selection : Theme.Board.courtyard
        context.setStrokeColor(outline.cgColor)
        context.setLineWidth(selected ? 1.5 : 1)
        if selected {
            context.setFillColor(outline.withAlphaComponent(0.10).cgColor)
            context.drawPath(using: .fillStroke)
        } else {
            context.strokePath()
        }
    }

    private func drawReference(_ reference: String, in bounds: Rect, locked: Bool, dimmed: Bool) {
        let boxWidth = bounds.width.millimeters * scale
        let boxHeight = bounds.height.millimeters * scale
        let fontSize = min(boxHeight * 0.32, boxWidth / CGFloat(max(reference.count, 2)) * 1.3, 16)
        guard fontSize >= 6 else { return }
        let text = [reference, locked ? "🔒" : ""].filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { return }
        let style = CanvasText.Style(size: fontSize, weight: .semibold, color: PlatformColor.white.withAlphaComponent(dimmed ? 0.45 : 0.9).cgColor)
        context.saveGState()
        context.setShadow(offset: .zero, blur: 2, color: PlatformColor.black.withAlphaComponent(0.6).cgColor)
        CanvasText.draw(text, style, centeredAt: map(bounds.center), in: context)
        context.restoreGState()
    }
}
