public enum DesignEditError: Error, Hashable, Sendable {
    case partNotFound(ID<Part>)
    case partLocked(ID<Part>)
    case duplicatePart(ID<Part>)
    case holeNotFound(ID<MountingHole>)
    case invalidValue(String)
}

extension DesignEditError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .partNotFound: "The part no longer exists."
        case .partLocked: "The part is locked. Unlock it to change it."
        case .duplicatePart: "The part is already on the board."
        case .holeNotFound: "The mounting hole no longer exists."
        case .invalidValue(let message): message
        }
    }
}

/// A named change to a design. Every change goes through an edit, which gives
/// undo/redo, a name for the Edit menu, and one place to enforce rules such as
/// part locks.
///
/// An edit either succeeds completely or leaves the design untouched.
public struct DesignEdit: Sendable {
    /// Shown in the Edit menu, e.g. "Undo Move U1".
    public let name: String
    private let body: @Sendable (inout Design) throws -> Void

    public init(name: String, _ body: @escaping @Sendable (inout Design) throws -> Void) {
        self.name = name
        self.body = body
    }

    public func apply(to design: inout Design) throws {
        var working = design
        try body(&working)
        working.maintainDimensions(previous: design)
        working.maintainPinLabels(previous: design)
        working.keepAINotesClear(previous: design)
        // The engineering review, and what it verified, were of the board
        // as it was.
        let reviewed = design.intent.engineeringReviewed && working.intent.engineeringReviewed
        let checked = !design.intent.pointChecks.isEmpty && working.intent.pointChecks == design.intent.pointChecks
        if reviewed || checked {
            var board = working
            board.intent = design.intent
            if board != design {
                working.intent.engineeringReviewed = working.intent.engineeringReviewed && !reviewed
                if checked { working.intent.pointChecks = [] }
            }
        }
        design = working
    }
}

// MARK: - Board

extension DesignEdit {
    /// Changes the board shape. When a rectangle is resized, each mounting hole
    /// keeps its distance to the nearest edge, so corner holes follow their corners.
    public static func setOutline(_ outline: Board.Outline) -> DesignEdit {
        DesignEdit(name: "Change Board Shape") { design in
            if case .rectangle(let width, let height, let cornerRadius) = outline {
                guard width > .zero, height > .zero else {
                    throw DesignEditError.invalidValue("Board width and height must be greater than 0.")
                }
                guard cornerRadius >= .zero, cornerRadius * 2 <= min(width, height) else {
                    throw DesignEditError.invalidValue("The corner radius must be between 0 and half the shorter side.")
                }
                if case .rectangle(let oldWidth, let oldHeight, _) = design.board.outline {
                    if width != oldWidth || height != oldHeight {
                        design.intent.boardSize = Size(width: width, height: height)
                    }
                    for index in design.board.holes.indices {
                        var position = design.board.holes[index].position
                        if position.x * 2 > oldWidth { position.x += width - oldWidth }
                        if position.y * 2 > oldHeight { position.y += height - oldHeight }
                        design.board.holes[index].position = position
                    }
                }
            }
            try validateSize(of: outline)
            // A pour over the whole board stays over the whole board.
            let old = design.board.outline.contour
            for index in design.zones.indices where design.zones[index].outline == old {
                design.zones[index].outline = outline.contour
            }
            design.board.outline = outline
        }
    }

    /// Resizes a rectangular board to `frame`, given in its current
    /// coordinates, as dragging a corner does. Parts, copper and pours stay
    /// where they are; mounting holes and parts measured from an edge move
    /// with it.
    public static func resizeBoard(to frame: Rect) -> DesignEdit {
        DesignEdit(name: "Resize Board") { design in
            guard let outline = design.board.resizedRectangle(width: frame.width, height: frame.height) else {
                throw DesignEditError.invalidValue("An imported outline keeps its shape.")
            }
            // The rectangle starts at the origin, so moving its lower-left
            // corner moves everything else the other way.
            let shift = Point(x: .zero - frame.min.x, y: .zero - frame.min.y)
            if shift != .zero {
                let move = Placement(position: shift)
                let board = design.board.outline.contour
                for index in design.parts.indices {
                    design.parts[index].placement.position = design.parts[index].placement.position + shift
                }
                for index in design.tracks.indices {
                    design.tracks[index].start = design.tracks[index].start + shift
                    design.tracks[index].end = design.tracks[index].end + shift
                }
                for index in design.vias.indices {
                    design.vias[index].position = design.vias[index].position + shift
                }
                for index in design.texts.indices {
                    design.texts[index].position = design.texts[index].position + shift
                }
                for index in design.zones.indices where design.zones[index].outline != board {
                    design.zones[index].outline = design.zones[index].outline.transformed(by: move)
                }
                design.board.cutouts = design.board.cutouts.map { $0.transformed(by: move) }
            }
            // Holes keep to their nearest edge; parts measured from the
            // board or a hole follow when the dimensions are kept.
            try setOutline(outline).apply(to: &design)
        }
    }

    /// Boards up to two meters across: past that, nothing could make them,
    /// and the autorouter and pour fill would run out of memory.
    private static func validateSize(of outline: Board.Outline) throws {
        let bounds = outline.contour.bounds
        guard max(bounds.width, bounds.height) <= Board.largestSide else {
            throw DesignEditError.invalidValue("Boards can be up to \(Int(Board.largestSide.millimeters)) mm across.")
        }
    }

    /// Replaces the board shape, cutouts and mounting holes, e.g. from an
    /// imported DXF. Parts stay where they are.
    public static func replaceBoardShape(outline: Contour, cutouts: [Contour], holes: [MountingHole]) -> DesignEdit {
        DesignEdit(name: "Import Board Outline") { design in
            guard outline.isClosed, outline.area > 1 else {
                throw DesignEditError.invalidValue("The outline must be a closed shape larger than 1 mm².")
            }
            try holes.forEach(validateHole)
            try validateSize(of: .custom(outline))
            design.board.outline = .custom(outline)
            design.board.cutouts = cutouts
            design.board.holes = holes
        }
    }

    public static func setFabProfile(_ id: String?) -> DesignEdit {
        DesignEdit(name: "Change Manufacturer") { design in
            design.board.fabProfileID = id
        }
    }

    public static func setSolderMask(_ mask: SolderMask) -> DesignEdit {
        DesignEdit(name: "Change Board Color") { design in
            design.board.solderMaskColor = mask == .green ? nil : mask
        }
    }

    public static func setStackup(_ stackup: Stackup) -> DesignEdit {
        DesignEdit(name: "Change Layer Stackup") { design in
            guard Stackup.supportedLayerCounts.contains(stackup.copperLayerCount) else {
                throw DesignEditError.invalidValue("\(stackup.copperLayerCount)-layer boards aren't supported.")
            }
            guard stackup.thickness > .zero else {
                throw DesignEditError.invalidValue("Board thickness must be greater than 0.")
            }
            let (before, after) = (design.board.stackup.copperLayerCount, stackup.copperLayerCount)
            design.board.stackup = stackup
            guard before != after else { return }
            // Copper follows its layer: the bottom stays the bottom, an inner
            // layer the new board still has stays where it is, and what was
            // on an inner layer that's gone is removed, to be routed again.
            func moved(_ layer: CopperLayer) -> CopperLayer? {
                if layer.index >= before - 1 { return CopperLayer(index: after - 1) }
                return layer.index < after - 1 ? layer : nil
            }
            design.tracks = design.tracks.compactMap { track in
                guard let layer = moved(track.layer) else { return nil }
                var track = track
                track.layer = layer
                return track
            }
            design.zones = design.zones.compactMap { zone in
                guard let layer = moved(zone.layer) else { return nil }
                var zone = zone
                zone.layer = layer
                return zone
            }
            // Vias go through the whole board.
            for index in design.vias.indices {
                design.vias[index].span = .top...CopperLayer(index: after - 1)
            }
        }
    }

    public static func addMountingHoles(_ holes: [MountingHole]) -> DesignEdit {
        DesignEdit(name: holes.count == 1 ? "Add Mounting Hole" : "Add Mounting Holes") { design in
            try holes.forEach(validateHole)
            design.board.holes += holes
        }
    }

    /// Replaces all mounting holes with one in each corner, `inset` from the edges.
    public static func placeCornerHoles(inset: Length, diameter: Length, plated: Bool = false) -> DesignEdit {
        DesignEdit(name: "Place Corner Holes") { design in
            guard inset > .zero else {
                throw DesignEditError.invalidValue("The inset must be greater than 0.")
            }
            let holes = design.board.cornerHolePositions(inset: inset).map {
                MountingHole(position: $0, diameter: diameter, plated: plated)
            }
            try holes.forEach(validateHole)
            design.board.holes = holes
        }
    }

    public static func updateMountingHole(
        _ id: ID<MountingHole>,
        name: String = "Edit Mounting Hole",
        _ change: @escaping @Sendable (inout MountingHole) -> Void
    ) -> DesignEdit {
        DesignEdit(name: name) { design in
            guard let index = design.board.holes.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.holeNotFound(id)
            }
            var hole = design.board.holes[index]
            change(&hole)
            try validateHole(hole)
            design.board.holes[index] = hole
        }
    }

    public static func removeMountingHoles(_ ids: Set<ID<MountingHole>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Delete Mounting Hole" : "Delete Mounting Holes") { design in
            if let missing = ids.first(where: { id in !design.board.holes.contains { $0.id == id } }) {
                throw DesignEditError.holeNotFound(missing)
            }
            design.board.holes.removeAll { ids.contains($0.id) }
        }
    }
}

private func validateHole(_ hole: MountingHole) throws {
    guard hole.diameter > .zero else {
        throw DesignEditError.invalidValue("The hole diameter must be greater than 0.")
    }
    guard hole.keepoutDiameter >= hole.diameter else {
        throw DesignEditError.invalidValue("The keepout can't be smaller than the hole.")
    }
}

// MARK: - Parts

extension DesignEdit {
    public static func addPart(_ part: Part) -> DesignEdit {
        DesignEdit(name: "Add \(part.reference)") { design in
            guard design.part(part.id) == nil else {
                throw DesignEditError.duplicatePart(part.id)
            }
            design.parts.append(part)
        }
    }

    /// Places a new part from the library, giving it the next free reference
    /// designator and storing its footprint in the design.
    public static func place(_ libraryPart: LibraryPart, at placement: Placement, id: ID<Part> = ID(), origin: Origin = .user) -> DesignEdit {
        DesignEdit(name: "Place \(libraryPart.name)") { design in
            guard design.part(id) == nil else {
                throw DesignEditError.duplicatePart(id)
            }
            let footprint = libraryPart.footprint
            design.footprints[footprint.id] = footprint
            if let symbol = libraryPart.symbol {
                design.symbols[symbol.id] = symbol
            }
            design.parts.append(Part(
                id: id,
                reference: design.nextReference(prefix: libraryPart.referencePrefix),
                library: LibraryReference(footprint: footprint.id, symbol: libraryPart.symbol?.id, model3D: footprint.model?.name),
                mpn: libraryPart.mpn,
                value: libraryPart.value,
                placement: placement,
                origin: origin
            ))
        }
    }

    /// Gives a placed part another footprint with the same pads and more,
    /// such as its version with thermal vias through the exposed pad: the
    /// wiring to its pads stays as it is.
    public static func replaceFootprint(of id: ID<Part>, with footprint: Footprint, name: String = "Add Thermal Vias") -> DesignEdit {
        DesignEdit(name: name) { design in
            let index = try unlockedPartIndex(id, in: design)
            design.footprints[footprint.id] = footprint
            design.parts[index].library.footprint = footprint.id
            design.parts[index].library.model3D = footprint.model?.name
        }
    }

    public static func movePart(_ id: ID<Part>, to placement: Placement) -> DesignEdit {
        DesignEdit(name: "Move Part") { design in
            let index = try unlockedPartIndex(id, in: design)
            design.parts[index].placement = placement
        }
    }

    /// Moves several parts by the same offset, e.g. a dragged selection.
    public static func moveParts(_ ids: Set<ID<Part>>, by offset: Point) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Move Part" : "Move Parts") { design in
            for id in ids {
                let index = try unlockedPartIndex(id, in: design)
                design.parts[index].placement.position = design.parts[index].placement.position + offset
            }
        }
    }

    /// Rotates parts about their own origins.
    public static func rotateParts(_ ids: Set<ID<Part>>, by angle: Angle) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Rotate Part" : "Rotate Parts") { design in
            for id in ids {
                let index = try unlockedPartIndex(id, in: design)
                design.parts[index].placement.rotation = (design.parts[index].placement.rotation + angle).normalized
            }
        }
    }

    /// Moves parts to the other side of the board, mirrored in place.
    public static func flipParts(_ ids: Set<ID<Part>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Flip Part" : "Flip Parts") { design in
            for id in ids {
                let index = try unlockedPartIndex(id, in: design)
                var placement = design.parts[index].placement
                placement.side = placement.side == .top ? .bottom : .top
                // Mirroring reverses the rotation direction as seen from the top.
                placement.rotation = Angle(millidegrees: -placement.rotation.millidegrees).normalized
                design.parts[index].placement = placement
            }
        }
    }

    public static func removeParts(_ ids: Set<ID<Part>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Delete Part" : "Delete Parts") { design in
            for id in ids {
                _ = try unlockedPartIndex(id, in: design)
            }
            design.parts.removeAll { ids.contains($0.id) }
            for netIndex in design.nets.indices {
                design.nets[netIndex].pins.removeAll { ids.contains($0.part) }
            }
            let used = Set(design.parts.map(\.library.footprint))
            design.footprints = design.footprints.filter { used.contains($0.key) }
            design.schematicLayout.placements.removeAll { ids.contains($0.part) }
            let usedSymbols = Set(design.parts.compactMap(\.library.symbol))
            design.symbols = design.symbols.filter { usedSymbols.contains($0.key) }
        }
    }

    public static func setPartLocked(_ id: ID<Part>, _ locked: Bool) -> DesignEdit {
        DesignEdit(name: locked ? "Lock Part" : "Unlock Part") { design in
            guard let index = design.parts.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.partNotFound(id)
            }
            design.parts[index].locked = locked
        }
    }

    /// Changes a part's reference designator, which must stay unique.
    public static func renamePart(_ id: ID<Part>, to reference: String) -> DesignEdit {
        DesignEdit(name: "Rename Part") { design in
            let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reference.isEmpty else {
                throw DesignEditError.invalidValue("A reference designator can't be empty.")
            }
            guard let index = design.parts.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.partNotFound(id)
            }
            guard !design.parts.contains(where: { $0.id != id && $0.reference == reference }) else {
                throw DesignEditError.invalidValue("\(reference) is already used by another part.")
            }
            design.parts[index].reference = reference
        }
    }

    public static func setPartValue(_ id: ID<Part>, to value: String?) -> DesignEdit {
        DesignEdit(name: "Change Value") { design in
            guard let index = design.parts.firstIndex(where: { $0.id == id }) else {
                throw DesignEditError.partNotFound(id)
            }
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            design.parts[index].value = trimmed?.isEmpty == false ? trimmed : nil
        }
    }

    /// Removes a part and disconnects its pins from every net. Tracks stay, so
    /// routing can be reused if the part comes back.
    public static func removePart(_ id: ID<Part>) -> DesignEdit {
        removeParts([id])
    }
}

private func unlockedPartIndex(_ id: ID<Part>, in design: Design) throws -> Int {
    guard let index = design.parts.firstIndex(where: { $0.id == id }) else {
        throw DesignEditError.partNotFound(id)
    }
    guard !design.parts[index].locked else {
        throw DesignEditError.partLocked(id)
    }
    return index
}

// MARK: - Intent

extension DesignEdit {
    public static func setIntentDescription(_ description: String) -> DesignEdit {
        DesignEdit(name: "Edit Description") { design in
            design.intent.description = description
        }
    }

    public static func choose(_ option: Decision.Option.ID?, for decisionID: Decision.ID) -> DesignEdit {
        DesignEdit(name: "Change Answer") { design in
            guard let index = design.intent.decisions.firstIndex(where: { $0.id == decisionID }) else {
                throw DesignEditError.invalidValue("That question no longer exists.")
            }
            if let option, option != Decision.ownAnswer || design.intent.decisions[index].ownAnswer == nil,
               !design.intent.decisions[index].options.contains(where: { $0.id == option }) {
                throw DesignEditError.invalidValue("That answer isn't one of the options.")
            }
            design.intent.decisions[index].chosen = option
        }
    }

    /// Answers a question in the user's own words; empty goes back to the
    /// recommended option.
    public static func answer(_ text: String, for decisionID: Decision.ID) -> DesignEdit {
        DesignEdit(name: "Change Answer") { design in
            guard let index = design.intent.decisions.firstIndex(where: { $0.id == decisionID }) else {
                throw DesignEditError.invalidValue("That question no longer exists.")
            }
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            design.intent.decisions[index].ownAnswer = text.isEmpty ? nil : text
            design.intent.decisions[index].chosen = text.isEmpty ? nil : Decision.ownAnswer
        }
    }
}

extension DesignEdit {
    /// This edit, recorded as the AI's work: the board needs the user's
    /// review again before it's exported or ordered.
    public var byAI: DesignEdit {
        DesignEdit(name: name) { design in
            try apply(to: &design)
            design.intent.aiChanged = true
            design.intent.reviewed = false
        }
    }

    /// The engineering review looked at the board as it is and left nothing
    /// to fix.
    public static let markEngineeringReviewed = DesignEdit(name: "Engineering Review") { design in
        design.intent.engineeringReviewed = true
    }

    /// What the engineering review made of the board as it is: whether it
    /// left nothing to fix, and the safety review's points it answered.
    public static func engineeringReview(passed: Bool, points: [PointCheck]) -> DesignEdit {
        DesignEdit(name: "Engineering Review") { design in
            if passed { design.intent.engineeringReviewed = true }
            design.intent.pointChecks = points
        }
    }

    /// The user's confirmation that they reviewed the board.
    public static let markReviewed = DesignEdit(name: "Mark as Reviewed") { design in
        design.intent.reviewed = true
    }
}
