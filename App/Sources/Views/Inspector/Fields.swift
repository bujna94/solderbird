import PCBCore
import SwiftUI

/// A numeric field that commits on Return, when focus leaves or when the
/// field goes away, and reverts on Escape.
///
/// A numeric `TextField` updates its binding on every keystroke, so typing
/// "150" would apply 1, 15 and 150 as separate edits. Typing goes into a draft
/// instead, and only the finished value is committed.
struct NumberField: View {
    let title: String
    let value: Double
    let unit: String
    /// A small button after the unit, such as "center".
    var accessory: AnyView?
    let onCommit: (Double) -> Void

    @State private var draft: Double?
    @FocusState private var isFocused: Bool

    init(_ title: String, value: Double, unit: String, accessory: AnyView? = nil, onCommit: @escaping (Double) -> Void) {
        self.title = title
        self.value = value
        self.unit = unit
        self.accessory = accessory
        self.onCommit = onCommit
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                TextField(title, value: Binding(
                    get: { draft ?? value },
                    set: { draft = $0 }
                ), format: .number.precision(.fractionLength(0...4)))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 90)
                .focused($isFocused)
                .onSubmit(commit)
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
                // Going away with something typed (another part was
                // selected, say): it belongs to what this field showed.
                .onDisappear(perform: commit)
                .onEscape {
                    draft = nil
                }
                Text(unit)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22, alignment: .leading)
                if let accessory {
                    accessory
                }
            }
        }
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        if draft != value {
            onCommit(draft)
        }
    }
}

/// A millimeter field backed by `Length`.
struct LengthField: View {
    let title: String
    let value: Length
    /// Centers the thing on the board along this field's axis, when given.
    var center: (() -> Void)?
    let onCommit: (Length) -> Void

    init(_ title: String, value: Length, center: (() -> Void)? = nil, onCommit: @escaping (Length) -> Void) {
        self.title = title
        self.value = value
        self.center = center
        self.onCommit = onCommit
    }

    var body: some View {
        NumberField(title, value: value.millimeters, unit: "mm", accessory: center.map { center in
            AnyView(
                Button("Center on Board", systemImage: title == "Y" ? "align.vertical.center" : "align.horizontal.center") { center() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Center on the board along \(title)")
            )
        }) { millimeters in
            let length = Length.mm(millimeters)
            if length != value { onCommit(length) }
        }
    }
}

/// A text field that commits on Return, when focus leaves or when the field
/// goes away.
struct CommitTextField: View {
    let title: String
    let value: String
    var prompt: String?
    let onCommit: (String) -> Void

    @State private var draft: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: Binding(get: { draft ?? value }, set: { draft = $0 }), prompt: prompt.map(Text.init))
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .focused($isFocused)
                .onSubmit(commit)
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
                .onDisappear(perform: commit)
                .onEscape { draft = nil }
        }
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        if draft != value { onCommit(draft) }
    }
}
