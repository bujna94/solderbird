/// A problem with the bare board that would stop it from being manufactured.
public enum BoardIssue: Hashable, Sendable {
    case outlineNotClosed
    case outlineTooSmall
    case holeOutsideBoard(ID<MountingHole>)
    case holeTooCloseToEdge(ID<MountingHole>, edgeDistance: Length, required: Length)
    case holesOverlap(ID<MountingHole>, ID<MountingHole>)

    public var message: String {
        switch self {
        case .outlineNotClosed:
            "The board outline isn't closed."
        case .outlineTooSmall:
            "The board is smaller than 1 mm²."
        case .holeOutsideBoard:
            "A mounting hole is outside the board."
        case .holeTooCloseToEdge(_, let distance, let required):
            "A mounting hole is \(distance.magnitude) from the board edge; it needs at least \(required)."
        case .holesOverlap:
            "Two mounting holes overlap."
        }
    }
}

extension Board {
    /// Checks the outline and mounting holes against the design rules.
    public func validate() -> [BoardIssue] {
        let contour = outline.contour
        guard contour.isClosed else { return [.outlineNotClosed] }

        var issues: [BoardIssue] = []
        if contour.area < 1 {
            issues.append(.outlineTooSmall)
        }

        let edges = [contour] + cutouts
        for hole in holes {
            let insideBoard = contour.contains(hole.position) && !cutouts.contains { $0.contains(hole.position) }
            guard insideBoard else {
                issues.append(.holeOutsideBoard(hole.id))
                continue
            }
            let centerDistance = edges.map { $0.distance(from: hole.position) }.min() ?? .zero
            let edgeDistance = centerDistance - hole.diameter / 2
            if edgeDistance < rules.edgeClearance {
                issues.append(.holeTooCloseToEdge(hole.id, edgeDistance: edgeDistance, required: rules.edgeClearance))
            }
        }

        for (index, hole) in holes.enumerated() {
            for other in holes[(index + 1)...] where hole.position.distance(to: other.position) < (hole.diameter + other.diameter) / 2 {
                issues.append(.holesOverlap(hole.id, other.id))
            }
        }
        return issues
    }
}
