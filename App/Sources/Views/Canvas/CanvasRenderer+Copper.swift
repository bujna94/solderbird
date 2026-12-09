import CoreGraphics
import PCBCore
import PCBRules

extension CanvasRenderer {
    func drawFill(_ fill: PolygonSet, color: PlatformColor) {
        guard !fill.isEmpty else { return }
        let path = CGMutablePath()
        for ring in fill.rings where ring.count > 2 {
            path.addLines(between: ring.map(map))
            path.closeSubpath()
        }
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath(using: .evenOdd)
    }

    func drawTrack(from start: Point, to end: Point, width: Length, color: PlatformColor, selected: Bool = false) {
        let path = CGMutablePath()
        path.move(to: map(start))
        path.addLine(to: map(end))
        context.addPath(path)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(max(width.millimeters * scale, 1))
        context.setLineCap(.round)
        context.strokePath()
        if selected {
            context.addPath(path)
            context.setStrokeColor(Theme.Canvas.selection.cgColor)
            context.setLineWidth(max(width.millimeters * scale * 0.35, 1))
            context.strokePath()
        }
    }

    /// A track piece that leads nowhere: a dark ghost of it with red dashes.
    func drawBrokenTrack(from start: Point, to end: Point, width: Length, selected: Bool) {
        let path = CGMutablePath()
        path.move(to: map(start))
        path.addLine(to: map(end))
        let points = width.millimeters * scale
        context.saveGState()
        context.setLineCap(.butt)
        context.addPath(path)
        context.setStrokeColor(PlatformColor(srgbRed: 0.12, green: 0.02, blue: 0.06, alpha: 0.45).cgColor)
        context.setLineWidth(max(points, 2))
        context.strokePath()
        context.addPath(path)
        context.setLineDash(phase: 0, lengths: [6, 4])
        context.setStrokeColor((selected ? Theme.Canvas.selection : Theme.Canvas.broken).cgColor)
        context.setLineWidth(max(points * 0.75, 1.75))
        context.strokePath()
        context.restoreGState()
    }

    func drawBrokenVia(_ via: Via) {
        let center = map(via.position)
        let radius = max(via.diameter.millimeters * scale / 2, 1.5) + 1
        context.saveGState()
        context.setLineDash(phase: 0, lengths: [3, 2.5])
        context.setStrokeColor(Theme.Canvas.broken.cgColor)
        context.setLineWidth(1.5)
        context.strokeEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.restoreGState()
    }

    func drawVia(_ via: Via, selected: Bool) {
        let center = map(via.position)
        let radius = max(via.diameter.millimeters * scale / 2, 1.5)
        let hole = max(via.drill.millimeters * scale / 2, 0.75)
        context.setFillColor((selected ? Theme.Canvas.selection : Theme.Board.via).cgColor)
        context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.setFillColor(Theme.Canvas.background.cgColor)
        context.fillEllipse(in: CGRect(x: center.x - hole, y: center.y - hole, width: hole * 2, height: hole * 2))
    }

    func drawRatsnest(_ lines: [RatsnestLine]) {
        guard !lines.isEmpty else { return }
        let path = CGMutablePath()
        for line in lines {
            path.move(to: map(line.start))
            path.addLine(to: map(line.end))
        }
        context.addPath(path)
        context.setStrokeColor(Theme.Board.ratsnest.cgColor)
        context.setLineWidth(1)
        context.strokePath()
    }
}
