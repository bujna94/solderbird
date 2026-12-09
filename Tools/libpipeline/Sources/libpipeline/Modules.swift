import Foundation
import PCBCore

/// Builds module footprints: composes KiCad footprints, then adds holes, the
/// module outline, a pin-1 marker and pad-shape overrides.
enum ModuleBuilder {
    /// Places `footprint` at `at`, rotated, renumbering numeric pads by
    /// `padOffset`, and keeps only the graphic layers asked for.
    static func place(_ footprint: Footprint, as component: ModuleSpec.Component) throws -> (pads: [Pad], graphics: [FootprintGraphic]) {
        guard component.at.count == 2 else {
            throw PipelineError(description: "\(component.kicad): `at` needs [x, y]")
        }
        let placement = Placement(position: .mm(component.at[0], component.at[1]), rotation: .degrees(component.rotation ?? 0))
        let offset = component.padOffset ?? 0
        let pads = footprint.pads.map { pad in
            var pad = pad
            pad.position = placement.apply(to: pad.position)
            pad.rotation = (pad.rotation + placement.rotation).normalized
            if offset != 0, let number = Int(pad.number) {
                pad.number = String(number + offset)
            }
            return pad
        }

        let keep: Set<FootprintGraphic.Layer> = Set((component.keepGraphics ?? ["silkscreen", "fabrication"]).compactMap(FootprintGraphic.Layer.init(rawValue:)))
        let graphics = footprint.graphics.filter { keep.contains($0.layer) }.map { graphic in
            var graphic = graphic
            graphic.shape = transformed(graphic.shape, by: placement)
            return graphic
        }
        return (pads, graphics)
    }

    /// The plated through-hole pads of `rows`.
    static func pads(_ rows: [ModuleSpec.PadRow], module: String) throws -> [Pad] {
        var pads: [Pad] = []
        for row in rows {
            let count = row.count ?? 1
            let pitch = row.pitch ?? [0, 0]
            let size = row.size ?? [1.7, 1.7]
            let drill = row.drill ?? 1.0
            guard row.at.count == 2, count >= 1, pitch.count == 2, size.count == 2, size.allSatisfy({ $0 > 0 }), drill > 0,
                  drill < min(size[0], size[1]), count == 1 || pitch != [0, 0] else {
                throw PipelineError(description: "\(module): pad row \(row.number) needs `at` [x, y], a positive count, a pitch, and a drill smaller than its pad")
            }
            for index in 0..<count {
                let number = row.number + index
                let shape: Pad.Shape
                switch row.shape {
                case "circle": shape = .circle
                case "rectangle": shape = .rectangle
                case "oval": shape = .oval
                case nil: shape = number == 1 ? .rectangle : (size[0] == size[1] ? .circle : .oval)
                case let other?: throw PipelineError(description: "\(module): unknown pad shape \(other)")
                }
                pads.append(Pad(
                    number: String(number),
                    kind: .throughHole,
                    shape: shape,
                    position: .mm(row.at[0] + Double(index) * pitch[0], row.at[1] + Double(index) * pitch[1]),
                    size: .mm(size[0], size[1]),
                    drill: .round(.mm(drill))
                ))
            }
        }
        let numbers = pads.map(\.number)
        guard Set(numbers).count == numbers.count else {
            throw PipelineError(description: "\(module): pad rows repeat a pad number")
        }
        return pads
    }

    /// Applies the module's holes, outline, courtyard, marker and pad shapes.
    static func decorate(_ footprint: inout Footprint, with spec: ModuleSpec) throws {
        for hole in spec.holes ?? [] {
            guard hole.at.count == 2, hole.diameter > 0 else {
                throw PipelineError(description: "\(footprint.id): a hole needs `at` [x, y] and a positive diameter")
            }
            let diameter = Length.mm(hole.diameter)
            footprint.pads.append(Pad(
                number: "",
                kind: .mechanical,
                shape: .circle,
                position: .mm(hole.at[0], hole.at[1]),
                size: Size(width: diameter, height: diameter),
                drill: .round(diameter)
            ))
        }

        for (number, shapeName) in spec.padShapes ?? [:] {
            let shape: Pad.Shape
            switch shapeName {
            case "circle": shape = .circle
            case "oval": shape = .oval
            case "rectangle": shape = .rectangle
            default: throw PipelineError(description: "\(footprint.id): unknown pad shape \(shapeName)")
            }
            guard footprint.pads.contains(where: { $0.number == number }) else {
                throw PipelineError(description: "\(footprint.id): no pad \(number) to reshape")
            }
            for index in footprint.pads.indices where footprint.pads[index].number == number {
                footprint.pads[index].shape = shape
            }
        }

        guard let outline = spec.outline else { return }
        guard outline.size.count == 2 else {
            throw PipelineError(description: "\(footprint.id): outline size needs [width, height]")
        }
        let center = Point.mm(outline.center?[0] ?? 0, outline.center?[1] ?? 0)
        let radius = outline.cornerRadius ?? 0
        func rectangle(grownBy amount: Double) -> Contour {
            let half = Point.mm(outline.size[0] / 2 + amount, outline.size[1] / 2 + amount)
            return .rectangle(Rect(center - half, center + half), cornerRadius: .mm(max(0, radius + amount)))
        }

        // KiCad's conventions: fabrication on the body outline, silkscreen just
        // outside it, courtyard 0.25 mm out unless the module asks for more.
        let silkOffset = 0.11
        let clearance = spec.courtyardClearance ?? 0.25
        footprint.graphics.removeAll { $0.layer == .courtyard }
        footprint.graphics += graphics(of: rectangle(grownBy: 0), layer: .fabrication, width: 0.1)
        footprint.graphics += graphics(of: rectangle(grownBy: silkOffset), layer: .silkscreen, width: 0.12)
        let courtyard = rectangle(grownBy: clearance)
        footprint.graphics += graphics(of: courtyard, layer: .courtyard, width: 0.05)
        footprint.courtyard = courtyard

        if spec.pinOneMarker == true {
            guard let pin1 = footprint.pads.first(where: { $0.number == "1" }) else {
                throw PipelineError(description: "\(footprint.id): pinOneMarker needs a pad 1")
            }
            footprint.graphics.append(pinOneMarker(pointingAt: pin1.position, outside: rectangle(grownBy: silkOffset).bounds))
        }
    }

    /// A filled triangle just outside the edge of `bounds` nearest to `pad`,
    /// pointing at it.
    private static func pinOneMarker(pointingAt pad: Point, outside bounds: Rect) -> FootprintGraphic {
        let gap = Length.mm(0.3), depth = Length.mm(0.6), half = Length.mm(0.35)
        let distances: [(Length, Int)] = [
            ((pad.x - bounds.min.x).magnitude, 0),
            ((bounds.max.x - pad.x).magnitude, 1),
            ((pad.y - bounds.min.y).magnitude, 2),
            ((bounds.max.y - pad.y).magnitude, 3),
        ]
        let side = distances.min { $0.0 < $1.0 }!.1
        let points: [Point]
        switch side {
        case 0:
            let tip = Point(x: bounds.min.x - gap, y: pad.y)
            points = [tip, Point(x: tip.x - depth, y: tip.y + half), Point(x: tip.x - depth, y: tip.y - half)]
        case 1:
            let tip = Point(x: bounds.max.x + gap, y: pad.y)
            points = [tip, Point(x: tip.x + depth, y: tip.y - half), Point(x: tip.x + depth, y: tip.y + half)]
        case 2:
            let tip = Point(x: pad.x, y: bounds.min.y - gap)
            points = [tip, Point(x: tip.x - half, y: tip.y - depth), Point(x: tip.x + half, y: tip.y - depth)]
        default:
            let tip = Point(x: pad.x, y: bounds.max.y + gap)
            points = [tip, Point(x: tip.x + half, y: tip.y + depth), Point(x: tip.x - half, y: tip.y + depth)]
        }
        return FootprintGraphic(layer: .silkscreen, shape: .polygon(points), strokeWidth: .mm(0.12), filled: true)
    }

    /// One line or arc graphic per contour segment.
    private static func graphics(of contour: Contour, layer: FootprintGraphic.Layer, width: Double) -> [FootprintGraphic] {
        var current = contour.start
        return contour.segments.map { segment in
            defer { current = segment.end }
            let shape: FootprintGraphic.Shape
            switch segment {
            case .line(let end):
                shape = .line(from: current, to: end)
            case .arc(let center, let end, let clockwise):
                shape = .arc(center: center, from: current, to: end, clockwise: clockwise)
            }
            return FootprintGraphic(layer: layer, shape: shape, strokeWidth: .mm(width))
        }
    }

    private static func transformed(_ shape: FootprintGraphic.Shape, by placement: Placement) -> FootprintGraphic.Shape {
        switch shape {
        case .line(let from, let to):
            .line(from: placement.apply(to: from), to: placement.apply(to: to))
        case .arc(let center, let from, let to, let clockwise):
            .arc(center: placement.apply(to: center), from: placement.apply(to: from), to: placement.apply(to: to), clockwise: clockwise)
        case .circle(let center, let radius):
            .circle(center: placement.apply(to: center), radius: radius)
        case .polygon(let points):
            .polygon(points.map(placement.apply(to:)))
        }
    }
}
