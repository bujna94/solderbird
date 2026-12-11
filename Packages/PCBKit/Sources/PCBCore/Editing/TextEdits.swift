// Board text: adding, moving, turning, changing and deleting it, as parts are.
// Changing a text by hand makes it the user's, so the connector labeller and
// the AI leave it alone from then on.

extension DesignEdit {
    public static func addText(_ text: BoardText) -> DesignEdit {
        DesignEdit(name: "Add Text") { design in
            guard !design.texts.contains(where: { $0.id == text.id }) else {
                throw DesignEditError.invalidValue("The text is already on the board.")
            }
            var text = text
            text.text = BoardText.cleaned(text.text)
            try validate(text)
            design.texts.append(text)
        }
    }

    /// Moves texts by the same offset, e.g. a dragged selection.
    public static func moveTexts(_ ids: Set<ID<BoardText>>, by offset: Point) -> DesignEdit {
        changeTexts(ids, name: "Move Text") { $0.position = $0.position + offset }
    }

    /// Puts a text's middle at `position`.
    public static func moveText(_ id: ID<BoardText>, to position: Point) -> DesignEdit {
        changeTexts([id], name: "Move Text") { $0.position = position }
    }

    /// Turns texts about their own middles.
    public static func rotateTexts(_ ids: Set<ID<BoardText>>, by angle: Angle) -> DesignEdit {
        changeTexts(ids, name: "Rotate Text") { $0.rotation = ($0.rotation + angle).normalized }
    }

    /// Moves texts to the other side of the board, mirrored in place.
    public static func flipTexts(_ ids: Set<ID<BoardText>>) -> DesignEdit {
        changeTexts(ids, name: "Flip Text") { text in
            text.side = text.side == .top ? .bottom : .top
            // Mirroring reverses the rotation direction as seen from the top.
            text.rotation = Angle(millidegrees: -text.rotation.millidegrees).normalized
        }
    }

    /// Puts texts on `side`, mirrored in place; those already there stay.
    public static func setTextSide(_ ids: Set<ID<BoardText>>, _ side: BoardSide) -> DesignEdit {
        changeTexts(ids, name: side == .top ? "Move Text to Top" : "Move Text to Bottom") { text in
            guard text.side != side else { return }
            text.side = side
            text.rotation = Angle(millidegrees: -text.rotation.millidegrees).normalized
        }
    }

    /// Changes what a text says.
    public static func editText(_ id: ID<BoardText>, to content: String) -> DesignEdit {
        changeTexts([id], name: "Edit Text") { $0.text = BoardText.cleaned(content) }
    }

    /// Changes the height of texts' capitals; the pen widens to suit.
    public static func setTextHeight(_ ids: Set<ID<BoardText>>, _ height: Length) -> DesignEdit {
        changeTexts(ids, name: "Change Text Size") { text in
            text.height = height
            text.strokeWidth = BoardText.strokeWidth(forHeight: height)
        }
    }

    public static func setTextsLocked(_ ids: Set<ID<BoardText>>, _ locked: Bool) -> DesignEdit {
        DesignEdit(name: locked ? "Lock Text" : "Unlock Text") { design in
            for id in ids {
                guard let index = design.texts.firstIndex(where: { $0.id == id }) else { throw textNotFound }
                design.texts[index].locked = locked
            }
        }
    }

    /// Puts `text` in place of the text with its id, all of it at once
    /// (words, place, angle, size, side), keeping whose it is: how the AI
    /// changes a text at the user's request.
    public static func replaceText(_ text: BoardText) -> DesignEdit {
        DesignEdit(name: "Change Text") { design in
            let index = try unlockedTextIndex(text.id, in: design)
            var text = text
            text.text = BoardText.cleaned(text.text)
            try validate(text)
            design.texts[index] = text
        }
    }

    public static func removeTexts(_ ids: Set<ID<BoardText>>) -> DesignEdit {
        DesignEdit(name: ids.count == 1 ? "Delete Text" : "Delete Texts") { design in
            for id in ids {
                _ = try unlockedTextIndex(id, in: design)
            }
            design.texts.removeAll { ids.contains($0.id) }
        }
    }

    /// Labels the pins of the connectors among `parts` (nil: every
    /// connector) with their nets, replacing the labels made before. See
    /// `Design.labelConnectorPins(parts:isConnector:)`.
    public static func labelConnectorPins(
        _ parts: Set<ID<Part>>? = nil,
        isConnector: (@Sendable (Part) -> Bool)? = nil
    ) -> DesignEdit {
        DesignEdit(name: "Label Connector Pins") { design in
            let count = design.labelConnectorPins(parts: parts, isConnector: isConnector)
            if count == 0, parts != nil {
                throw DesignEditError.invalidValue("Nothing to label: connect the connector's pins to named nets first, and leave room beside them.")
            }
        }
    }

    /// Any change to texts, checked as a whole: the board view's inspector
    /// uses it for what the named edits don't cover.
    public static func changeTexts(
        _ ids: Set<ID<BoardText>>,
        name: String = "Edit Text",
        _ change: @escaping @Sendable (inout BoardText) -> Void
    ) -> DesignEdit {
        DesignEdit(name: name) { design in
            for id in ids {
                let index = try unlockedTextIndex(id, in: design)
                var text = design.texts[index]
                change(&text)
                text.origin = .user
                try validate(text)
                design.texts[index] = text
            }
        }
    }

    private static let textNotFound = DesignEditError.invalidValue("The text no longer exists.")

    private static func unlockedTextIndex(_ id: ID<BoardText>, in design: Design) throws -> Int {
        guard let index = design.texts.firstIndex(where: { $0.id == id }) else { throw textNotFound }
        guard !design.texts[index].locked else {
            throw DesignEditError.invalidValue("The text is locked. Unlock it to change it.")
        }
        return index
    }

    private static func validate(_ text: BoardText) throws {
        guard !text.text.isEmpty else {
            throw DesignEditError.invalidValue("Text can't be empty. Delete it instead.")
        }
        guard text.text.count <= 200 else {
            throw DesignEditError.invalidValue("Text can be up to 200 characters.")
        }
        guard text.height >= .mm(0.3), text.height <= BoardText.largestHeight else {
            throw DesignEditError.invalidValue("Text can be 0.3 to \(Int(BoardText.largestHeight.millimeters)) mm high.")
        }
        guard text.strokeWidth > .zero, text.strokeWidth < text.height else {
            throw DesignEditError.invalidValue("The text's line width must be greater than 0 and less than its height.")
        }
    }
}
