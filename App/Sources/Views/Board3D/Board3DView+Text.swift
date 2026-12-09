import PCBCore
import SwiftUI

/// Text being typed with the Text tool in 3D, and where it goes.
struct TextInput3D: Identifiable {
    let id = UUID()
    var position: Point
    var text = ""
}

// Board text in 3D: the Text tool's field, picking printed text and
// outlining the selected text.
extension Board3DView {
    /// The text printed under the pointer, on the face the camera sees.
    func text(at location: CGPoint, in size: CGSize) -> BoardText? {
        guard let camera, let point = boardPoint(at: location, in: size) else { return nil }
        let side: BoardSide = camera.isUnderneath ? .bottom : .top
        let slack = Length.mm(0.4)
        return editor.design.texts.last { text in
            text.side == side && (text.outline.contains(point) || text.outline.distance(from: point) <= slack)
        }
    }

    /// A click with the Text tool opens a field there to type the text.
    func beginTextInput(at location: CGPoint, in size: CGSize) {
        guard let point = boardPoint(at: location, in: size), editor.design.board.bounds.contains(point) else { return }
        textInput = TextInput3D(position: Self.snapped(point))
    }

    /// Adds what was typed, if anything, and goes back to selecting.
    func commitTextInput() {
        guard let input = textInput else { return }
        textInput = nil
        let content = BoardText.cleaned(input.text)
        guard !content.isEmpty else { return }
        editor.addText(content, at: input.position)
        editor.tool = .select
    }

    @ViewBuilder
    func textLayer(in size: CGSize) -> some View {
        let outlines = editor.selectedTextItems.compactMap { text -> Path? in
            let points = text.outline.flattened(tolerance: .mm(0.05)).compactMap { screenPoint($0, in: size) }
            guard points.count >= 3 else { return nil }
            var path = Path()
            path.addLines(points)
            path.closeSubpath()
            return path
        }
        ZStack {
            Canvas { context, _ in
                let color = Color(platform: Theme.Canvas.selection)
                for path in outlines {
                    context.fill(path, with: .color(color.opacity(0.12)))
                    context.stroke(path, with: .color(color), lineWidth: 1.5)
                }
            }
            .allowsHitTesting(false)
            if let input = textInput, let center = screenPoint(input.position, in: size) {
                TextField("Text on the board", text: Binding(
                    get: { textInput?.text ?? "" },
                    set: { textInput?.text = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 180)
                .focused($textInputFocused)
                .onSubmit(commitTextInput)
                .onEscape { textInput = nil }
                .position(center)
                .accessibilityLabel("Text to print on the board")
                .id(input.id)
                .onAppear { textInputFocused = true }
                .onChange(of: textInputFocused) { _, focused in
                    // Clicking elsewhere adds what was typed, as Return does.
                    if !focused, textInput?.id == input.id { commitTextInput() }
                }
            }
        }
    }
}
