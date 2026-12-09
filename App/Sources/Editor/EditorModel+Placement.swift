import PCBCore

/// Finding room for parts: Auto Place and Grow Board.
extension EditorModel {
    /// Parts waiting beside the board, clear of it, as parts that didn't fit
    /// are left.
    var partsOffBoard: [Part] {
        design.partsOffBoard
    }

    /// Finds room on the board for `parts`, by default the selected parts or,
    /// with nothing selected, the parts waiting beside it, leaving everything
    /// else where it is. Parts with no room stay where they are.
    func autoPlace(_ parts: [Part]? = nil) {
        guard placementWork == nil else { return }
        let targets = (parts ?? (selection.isEmpty ? partsOffBoard : selectedParts)).filter { !$0.locked && design.footprint(of: $0) != nil }
        guard !targets.isEmpty else {
            show(selection.isEmpty ? "Every part is on the board." : "The selected parts are locked.")
            return
        }
        let original = design
        placementWork = .placing
        placementResult = nil
        Task {
            let moves = await Task.detached(priority: .userInitiated) {
                original.autoPlacement(of: targets)
            }.value
            placementWork = nil
            // Edited meanwhile: the arrangement no longer applies.
            guard let moves, design == original else { return }
            let fitting = moves.filter(\.fits)
            if !fitting.isEmpty {
                perform(DesignEdit(name: "Auto Place") { design in
                    for move in fitting {
                        try DesignEdit.movePart(move.part, to: move.placement).apply(to: &design)
                    }
                })
            }
            let stillOff = moves.count - fitting.count
            let message = stillOff == 0
                ? "Placed \(fitting.count == 1 ? "the part" : "all \(fitting.count) parts")."
                : fitting.isEmpty
                    ? "There's no room for \(stillOff == 1 ? "it" : "them") on the board."
                    : "Placed \(fitting.count); \(stillOff) still \(stillOff == 1 ? "doesn't" : "don't") fit."
            if stillOff > 0 && !partsOffBoard.isEmpty {
                // Said in the banner, next to Grow Board.
                placementResult = message
            } else {
                show(stillOff > 0 ? message + " Grow the board, or remove some parts." : message)
            }
        }
    }

    /// Makes the board just big enough for the parts waiting beside it, and
    /// places them.
    func growBoardToFit() {
        guard placementWork == nil else { return }
        guard case .rectangle(let width, let height, let radius) = design.board.outline else {
            show("An imported outline keeps its shape. Choose Rectangle in the inspector to grow the board.")
            return
        }
        let targets = partsOffBoard.filter { !$0.locked && design.footprint(of: $0) != nil }
        guard !targets.isEmpty else { return }
        let original = design
        placementWork = .growing(width: width.millimeters, height: height.millimeters)
        placementResult = nil
        let progress: @Sendable (Double, Double) -> Void = { [weak self] width, height in
            Task { @MainActor in
                if self?.placementWork != nil { self?.placementWork = .growing(width: width, height: height) }
            }
        }
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                original.smallestBoard(fitting: targets, width: width, height: height, cornerRadius: radius, progress: progress)
            }.value
            placementWork = nil
            guard design == original else { return }
            guard let found else {
                show("These parts need more than twice the board. Set a bigger size in the inspector.")
                return
            }
            perform(DesignEdit(name: "Grow Board to Fit") { design in
                try DesignEdit.setOutline(.rectangle(width: found.width, height: found.height, cornerRadius: radius)).apply(to: &design)
                for move in found.moves {
                    try DesignEdit.movePart(move.part, to: move.placement).apply(to: &design)
                }
            })
            show("The board is now \(DimensionPicking.format(found.width.millimeters)) × \(DimensionPicking.format(found.height.millimeters)) mm, and everything fits.")
        }
    }
}

/// What Auto Place or Grow Board is working on.
enum PlacementWork: Equatable {
    case placing
    /// Trying a board of this size, in millimeters.
    case growing(width: Double, height: Double)
}

extension EditorModel {
    /// Whether the board is a plain rectangle, which Grow Board can resize.
    var boardIsRectangle: Bool {
        if case .rectangle = design.board.outline { return true }
        return false
    }
}
