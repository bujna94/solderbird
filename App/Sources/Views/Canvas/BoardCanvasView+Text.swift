import SwiftUI
import PCBCore

// Board text on the canvas: the Text tool's field, where a click puts the
// new text, and finding the text under the pointer.
extension BoardCanvasView {
    /// The text under `point`, working side first, as parts are found.
    func text(at point: CGPoint) -> BoardText? {
        let location = boardPoint(point)
        let working: BoardSide = activeLayer == .bottom(of: design.board.stackup) ? .bottom : .top
        // A little slack around thin lettering, a few points on screen.
        let slack = Length.mm(3 / scale)
        let ordered = design.texts.filter { $0.side != working } + design.texts.filter { $0.side == working }
        return ordered.last { text in
            let box = text.bounds
            guard location.x >= box.min.x - slack, location.x <= box.max.x + slack,
                  location.y >= box.min.y - slack, location.y <= box.max.y + slack else { return false }
            return text.outline.contains(location) || text.outline.distance(from: location) <= slack
        }
    }

    // MARK: The Text tool

    /// A click with the Text tool opens a field there to type the text.
    func textMouseDown(at location: CGPoint) {
        if textField != nil {
            commitTextField()
            return
        }
        showTextField(at: snappedText(boardPoint(location)))
    }

    private func snappedText(_ point: Point) -> Point {
        let step = Self.gridStep.nanometers
        func snap(_ value: Length) -> Length { .nm(Int64((Double(value.nanometers) / Double(step)).rounded()) * step) }
        return Point(x: snap(point.x), y: snap(point.y))
    }

    private func showTextField(at position: Point) {
        let field = CanvasTextField.make(text: "", placeholder: "Text on the board", size: 13, accessibilityLabel: "Text to print on the board", delegate: self)
        let size = CGSize(width: 180, height: 22)
        let center = viewPoint(position)
        place(field, CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
        addSubview(field)
        textField = field
        textFieldPosition = position
        focus(field, selectingAll: false)
    }

    /// Adds what was typed, if anything, and goes back to selecting.
    func commitTextField() {
        guard let field = textField, let position = textFieldPosition else { return }
        let content = BoardText.cleaned(field.textValue)
        closeTextField()
        takeFocus()
        guard !content.isEmpty, let editor else { return }
        editor.addText(content, at: position)
        editor.tool = .select
    }

    func cancelTextField() {
        guard textField != nil else { return }
        closeTextField()
        takeFocus()
    }

    private func closeTextField() {
        let field = textField
        textField = nil
        textFieldPosition = nil
        field?.removeFromSuperview()
    }
}
