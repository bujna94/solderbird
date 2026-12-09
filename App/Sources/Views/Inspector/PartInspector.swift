import PCBCore
import SwiftUI

struct PartInspector: View {
    let editor: EditorModel
    let part: Part

    private var footprint: Footprint? { editor.design.footprint(of: part) }
    private var description: PartDescription { PartDescription(part, in: editor.design, library: editor.library) }

    /// A web search for the part and its datasheet.
    static func searchURL(for name: String) -> URL? {
        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: "\(name) datasheet")]
        return components?.url
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: Theme.Spacing.regular) {
                    if let footprint {
                        FootprintThumbnail(footprint: footprint, size: 52)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(description.title)
                            .font(.title2.weight(.semibold))
                        if let package = description.package {
                            Text(package)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 2)
                // What it is and does, and what it's for on this board.
                if let what = description.what {
                    Text(what)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let why = description.why {
                    Label(why, systemImage: "sparkles")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if description.datasheet != nil || description.lookup != nil {
                    HStack(spacing: Theme.Spacing.regular) {
                        if let datasheet = description.datasheet {
                            Link(destination: datasheet) { Label("Datasheet", systemImage: "doc.text") }
                        }
                        if let lookup = description.lookup, let search = Self.searchURL(for: lookup) {
                            Link(destination: search) { Label("Search online", systemImage: "magnifyingglass") }
                        }
                    }
                    .font(.callout)
                }
            }

            PartProblems(editor: editor, parts: [part.id])

            Section("Identity") {
                CommitTextField(title: "Reference", value: part.reference) { reference in
                    change(.renamePart(part.id, to: reference))
                }
                CommitTextField(title: "Value", value: part.value ?? "", prompt: "None") { value in
                    change(.setPartValue(part.id, to: value))
                }
                if let mpn = part.mpn {
                    LabeledContent("Part number", value: mpn)
                }
            }

            Section("Placement") {
                LengthField("X", value: part.placement.position.x, center: { center(.x) }) { x in
                    move { $0.position.x = x }
                }
                LengthField("Y", value: part.placement.position.y, center: { center(.y) }) { y in
                    move { $0.position.y = y }
                }
                NumberField("Rotation", value: part.placement.rotation.degrees, unit: "°") { degrees in
                    move { $0.rotation = Angle.degrees(degrees).normalized }
                }
                Picker("Side", selection: Binding(
                    get: { part.placement.side },
                    set: { side in if side != part.placement.side { editor.perform(.flipParts([part.id])) } }
                )) {
                    Text("Top").tag(BoardSide.top)
                    Text("Bottom").tag(BoardSide.bottom)
                }
                .pickerStyle(.segmented)
                Toggle("Locked", isOn: Binding(
                    get: { part.locked },
                    set: { editor.perform(.setPartLocked(part.id, $0)) }
                ))
            }

            if !connections.isEmpty {
                Section("Pins") {
                    ForEach(connections, id: \.pad) { connection in
                        HStack {
                            Text(connection.pad).monospacedDigit().frame(minWidth: 28, alignment: .leading)
                            Text(connection.name).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            Text(connection.net ?? "—").fontWeight(connection.net == nil ? .regular : .medium)
                                .foregroundStyle(connection.net == nil ? .tertiary : .primary)
                        }
                        .font(.callout)
                    }
                    if editor.isConnector(part) {
                        Button("Label Pins on the Board", systemImage: "tag") { editor.labelConnectorPins([part.id]) }
                            .help("Print each pin's net beside it on the silkscreen, such as GND or +5V, and + and − at a power input")
                    }
                }
            }

            Section {
                PartActions(editor: editor)
            }
        }
        .formStyle(.grouped)
    }

    /// Each pad with its pin name and net, in footprint order.
    private var connections: [(pad: String, name: String, net: String?)] {
        guard let footprint else { return [] }
        let design = editor.design
        let names = design.symbol(of: part)?.pinMap() ?? [:]
        let nets = design.netsByPin
        var seen = Set<String>()
        return footprint.pads.compactMap { pad in
            guard !pad.number.isEmpty, seen.insert(pad.number).inserted else { return nil }
            let net = nets[PinReference(part: part.id, pad: pad.number)].flatMap { design.net($0)?.name }
            let name = names[pad.number]?.name ?? ""
            return (pad.number, DisplayText.pinName(name), net)
        }
    }

    /// Moves the part so its body is centered on the board along `axis`.
    private func center(_ axis: PlacementDimension.Axis) {
        guard let body = editor.design.courtyard(of: part)?.bounds else { return }
        let board = editor.design.board.bounds
        let offset = axis == .x ? board.center.x - body.center.x : board.center.y - body.center.y
        guard offset != .zero else { return }
        move { axis == .x ? ($0.position.x += offset) : ($0.position.y += offset) }
    }

    private func move(_ change: (inout Placement) -> Void) {
        var placement = part.placement
        change(&placement)
        self.change(.movePart(part.id, to: placement))
    }

    /// Applies a field's edit to the part, if it's still on the board: a
    /// field commits what was typed as the inspector goes away, and that
    /// can be because the part was deleted.
    private func change(_ edit: DesignEdit) {
        guard editor.design.part(part.id) != nil else { return }
        editor.perform(edit)
    }
}

struct MultiPartInspector: View {
    let editor: EditorModel

    var body: some View {
        Form {
            Section {
                LabeledContent("Selected", value: "\(editor.selection.count) parts")
                Text(editor.selectedParts.map(\.reference).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                PartActions(editor: editor)
            }
            PartProblems(editor: editor, parts: editor.selection)
        }
        .formStyle(.grouped)
    }
}

/// What the checks found wrong with the selected parts, such as an
/// overlap or a pad too close to another, as listed under the problems
/// badge. Nothing shows while there's nothing wrong.
struct PartProblems: View {
    let editor: EditorModel
    let parts: Set<ID<Part>>

    /// More is a list for the problems badge.
    private static let limit = 6

    var body: some View {
        let problems = editor.problems(involving: parts).filter { $0.severity != .todo }
        if !problems.isEmpty {
            Section {
                ForEach(problems.prefix(Self.limit)) { problem in
                    Label {
                        Text(problem.message)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: problem.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(problem.severity == .error ? Color.red : Color.orange)
                    }
                    .font(.callout)
                }
                if problems.count > Self.limit {
                    Text("and \(problems.count - Self.limit) more")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(problems.count == 1 ? "Problem" : "Problems")
            }
        }
    }
}

/// Rotate, flip, lock and delete for the current selection.
struct PartActions: View {
    let editor: EditorModel

    var body: some View {
        let states = editor.selectedParts.map(\.locked) + editor.selectedTextItems.map(\.locked)
        let locked = !states.isEmpty && states.allSatisfy { $0 }
        HStack {
            Button("Rotate", systemImage: "rotate.left") { editor.rotateSelection() }
                .help("Rotate 90° counter-clockwise (R)")
            Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { editor.flipSelection() }
                .help("Move to the other side of the board (F)")
            Button(locked ? "Unlock" : "Lock", systemImage: locked ? "lock.open" : "lock") { editor.toggleLockSelection() }
                .help(locked ? "Allow moving (L)" : "Prevent moving, by you or the AI (L)")
            Spacer()
            Button("Delete", systemImage: "trash", role: .destructive) { editor.deleteSelection() }
                .help("Delete (⌫)")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.large)
    }
}
