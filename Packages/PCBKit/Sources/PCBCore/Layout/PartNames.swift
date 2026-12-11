/// A part's name ("U1", "SW4") as printed on the silkscreen, and where the
/// part was when it was placed, so it can follow the part while it's
/// dragged.
public struct PartName: Hashable, Sendable {
    public var text: BoardText
    /// The part's placement the name was worked out for.
    public var placement: Placement

    /// The name for the part at `placement`: moved along with it, or nil
    /// once it's on the other side (until it's worked out again).
    public func text(at placement: Placement) -> BoardText? {
        guard placement.side == self.placement.side else { return nil }
        var moved = text
        moved.position = text.position + (placement.position - self.placement.position)
        return moved
    }
}

extension Design {
    /// Where each part's name is printed: beside the part (never under it,
    /// where the part would hide it once built), upright and all the same
    /// size, clear of pads, holes, the board edge, the board's text and the
    /// other names. Above the part first, as is usual, then below, right
    /// and left. A part with no clear spot gets no name rather than one
    /// squeezed in; mounting holes get none.
    ///
    /// The bigger parts are named first: on a crowded board it's the small
    /// ones that go without.
    public func partNames(height: Length = BoardText.defaultHeight) -> [ID<Part>: PartName] {
        var obstacles = LabelObstacles(design: self)
        let strokeWidth = BoardText.strokeWidth(forHeight: height)
        let gap = Self.pinLabelGap
        let named = parts.compactMap { part -> (Part, Rect)? in
            guard !part.reference.isEmpty, footprint(of: part)?.id.hasPrefix("MountingHole:") != true,
                  let courtyard = courtyard(of: part)?.bounds else { return nil }
            return (part, courtyard)
        }
        let order = named.sorted { first, second in
            let (a, b) = (first.1.width.millimeters * first.1.height.millimeters, second.1.width.millimeters * second.1.height.millimeters)
            return a != b ? a > b : first.0.reference < second.0.reference
        }
        var names: [ID<Part>: PartName] = [:]
        for (part, courtyard) in order {
            var text = BoardText(text: part.reference, position: courtyard.center, side: part.placement.side, height: height, strokeWidth: strokeWidth, origin: .ai)
            let box = text.bounds
            let above = courtyard.max.y + gap - box.min.y
            let below = courtyard.min.y - gap - box.max.y
            let right = courtyard.max.x + gap - box.min.x
            let left = courtyard.min.x - gap - box.max.x
            let alignLeft = courtyard.min.x - box.min.x
            let alignRight = courtyard.max.x - box.max.x
            let alignTop = courtyard.max.y - box.max.y
            let alignBottom = courtyard.min.y - box.min.y
            let shifts: [(Length, Length)] = [
                (.zero, above), (.zero, below), (right, .zero), (left, .zero),
                (alignLeft, above), (alignRight, above), (alignLeft, below), (alignRight, below),
                (right, alignTop), (right, alignBottom), (left, alignTop), (left, alignBottom),
            ]
            for (x, y) in shifts {
                text.position = courtyard.center + Point(x: x, y: y)
                let bounds = text.bounds
                guard obstacles.isClear(bounds, side: text.side, besides: part.id) else { continue }
                obstacles.texts.append((bounds, text.side))
                names[part.id] = PartName(text: text, placement: part.placement)
                break
            }
        }
        return names
    }
}
