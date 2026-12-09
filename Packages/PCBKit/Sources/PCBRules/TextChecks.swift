import PCBCore

/// A problem with text on the silkscreen: the fab would print it cut short,
/// or not at all.
public struct TextIssue: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Some or all of the text is past the board edge or over a cutout.
        case offBoard
        /// The text runs over exposed pads, which fabs clip silkscreen off.
        case overPads
        /// Smaller or thinner than the fab prints legibly.
        case tooSmall
        /// Printed over other text on the same side, so neither reads.
        case overlapsText
        /// Printed where a part sits, so the part hides it once built.
        case underPart
    }

    public var kind: Kind
    public var text: ID<BoardText>
    public var message: String
    /// The parts whose pads the text runs over.
    public var parts: [ID<Part>]
    /// The text's middle.
    public var location: Point
}

extension Design {
    /// Checks each text against the board edge, the pads on its side and,
    /// given a fab, the smallest text it prints.
    public func textIssues(profile: FabProfile? = nil) -> [TextIssue] {
        guard !texts.isEmpty else { return [] }
        let outline = board.outline.contour
        let bottom = CopperLayer.bottom(of: board.stackup)
        let pads = padInstances()
        let references = Dictionary(parts.map { ($0.id, $0.reference) }, uniquingKeysWith: { first, _ in first })
        var issues: [TextIssue] = []
        var placed: [(text: BoardText, shape: Contour)] = []
        for text in texts {
            let shape = text.outline
            let quoted = "Text \"\(text.text)\""
            func add(_ kind: TextIssue.Kind, _ message: String, parts: [ID<Part>] = []) {
                issues.append(TextIssue(kind: kind, text: text.id, message: message, parts: parts, location: text.position))
            }

            if !outline.encloses(shape) || board.cutouts.contains(where: { $0.intersects(shape) }) {
                add(.offBoard, "\(quoted) runs past the board edge, so it won't be printed in full.")
            }

            let layer = text.side == .top ? CopperLayer.top : bottom
            let bounds = shape.bounds
            var covered: [ID<Part>] = []
            for pad in pads where pad.layers.contains(layer) && !covered.contains(pad.part) {
                let box = pad.contour.bounds
                guard box.min.x < bounds.max.x, bounds.min.x < box.max.x, box.min.y < bounds.max.y, bounds.min.y < box.max.y else { continue }
                if pad.contour.intersects(shape) { covered.append(pad.part) }
            }
            if !covered.isEmpty {
                let names = covered.compactMap { references[$0] }.sorted(by: naturalOrder)
                let whose = names.isEmpty ? "pads" : "\(names.joined(separator: " and "))'s pads"
                add(.overPads, "\(quoted) runs over \(whose); the fab clips silkscreen off exposed copper. Move it clear.", parts: covered)
            }

            // Over a part's pads says it already.
            let under = partsUnder(text).filter { !covered.contains($0) }
            if !under.isEmpty {
                let names = under.compactMap { references[$0] }.sorted(by: naturalOrder)
                add(.underPart, "\(quoted) runs under \(names.isEmpty ? "a part" : names.joined(separator: " and ")), so it will be hidden once the board is built. Move it clear.", parts: under)
            }

            // Reported on the later of the two, so a new note hears of it.
            let crossed = placed.filter { other in
                guard other.text.side == text.side else { return false }
                let box = other.shape.bounds
                guard box.min.x < bounds.max.x, bounds.min.x < box.max.x, box.min.y < bounds.max.y, bounds.min.y < box.max.y else { return false }
                return other.shape.intersects(shape)
            }
            if let other = crossed.first {
                add(.overlapsText, "\(quoted) is printed over \"\(other.text.text)\", so neither can be read. Move one of them.")
            }
            placed.append((text, shape))

            if let profile, text.height < profile.minSilkscreenHeight || text.strokeWidth < profile.minSilkscreenWidth {
                add(.tooSmall, "\(quoted) is too small for \(profile.name) to print clearly: it needs text at least \(profile.minSilkscreenHeight) high with lines \(profile.minSilkscreenWidth) wide.")
            }
        }
        return issues
    }
}
