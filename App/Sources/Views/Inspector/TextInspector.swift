import PCBCore
import SwiftUI

/// Selected board text: what it says, its size, side and place.
struct TextInspector: View {
    let editor: EditorModel
    /// The selection this inspector was made for. Its fields change these,
    /// not whatever is selected by the time a field commits.
    let selectedTexts: Set<ID<BoardText>>

    init(editor: EditorModel) {
        self.editor = editor
        selectedTexts = editor.selectedTexts
    }

    private var texts: [BoardText] { editor.design.texts.filter { selectedTexts.contains($0.id) } }

    var body: some View {
        let texts = texts
        Form {
            if texts.count == 1, let text = texts.first {
                Section {
                    CommitTextField(title: "Text", value: text.text) { content in
                        change(.editText(text.id, to: content))
                    }
                    if text.pin != nil, let part = text.pin.flatMap({ editor.design.part($0.part) }) {
                        Label(text.origin == .ai ? "Labels a pin of \(part.reference). It moves with the part." : "Labels a pin of \(part.reference).", systemImage: "tag")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Placement") {
                    LengthField("X", value: text.position.x) { x in
                        change(.moveText(text.id, to: Point(x: x, y: text.position.y)))
                    }
                    LengthField("Y", value: text.position.y) { y in
                        change(.moveText(text.id, to: Point(x: text.position.x, y: y)))
                    }
                    NumberField("Rotation", value: text.rotation.degrees, unit: "°") { degrees in
                        change(.changeTexts([text.id], name: "Rotate Text") { $0.rotation = PCBCore.Angle.degrees(degrees).normalized })
                    }
                }
            } else {
                Section {
                    LabeledContent("Selected", value: "\(texts.count) texts")
                }
            }
            if let first = texts.first {
                Section("Print") {
                    LengthField("Height", value: first.height) { height in
                        change(.setTextHeight(selectedTexts, height))
                    }
                    Picker("Side", selection: Binding(
                        get: { first.side },
                        set: { side in change(.setTextSide(selectedTexts, side)) }
                    )) {
                        Text("Top").tag(BoardSide.top)
                        Text("Bottom").tag(BoardSide.bottom)
                    }
                    .pickerStyle(.segmented)
                    Toggle("Locked", isOn: Binding(
                        get: { texts.allSatisfy(\.locked) },
                        set: { change(.setTextsLocked(selectedTexts, $0)) }
                    ))
                }
            }
            TextProblems(editor: editor, texts: texts)
            Section {
                PartActions(editor: editor)
            }
        }
        .formStyle(.grouped)
    }

    /// Applies a field's edit, if the texts are still on the board: a field
    /// commits what was typed as the inspector goes away, and that can be
    /// because the text was deleted.
    private func change(_ edit: DesignEdit) {
        guard editor.design.texts.contains(where: { selectedTexts.contains($0.id) }) else { return }
        editor.perform(edit)
    }
}

/// What the checks found wrong with the selected texts: over pads, past
/// the edge, too small to print.
private struct TextProblems: View {
    let editor: EditorModel
    let texts: [BoardText]

    var body: some View {
        let positions = Set(texts.map(\.position))
        let problems = editor.analysis.problems.filter { problem in
            problem.severity != .todo && problem.message.hasPrefix("Text \"") && problem.location.map(positions.contains) == true
        }
        if !problems.isEmpty {
            Section(problems.count == 1 ? "Problem" : "Problems") {
                ForEach(problems) { problem in
                    Label {
                        Text(problem.message)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.orange)
                    }
                    .font(.callout)
                }
            }
        }
    }
}
