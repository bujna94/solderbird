import PCBCore
import PCBRules
import SwiftUI

struct BoardInspector: View {
    let editor: EditorModel

    @State private var cornerInset = Length.mm(10)
    @State private var cornerDiameter = Length.mm(3.2)
    @State private var cornerPlated = false

    private var board: Board { editor.design.board }

    var body: some View {
        Form {
            boardSection
            stackupSection
            holesSection
            Section {
                ReportProblemCard()
            }
        }
        .formStyle(.grouped)
    }

    private var boardSection: some View {
        Section("Shape") {
            switch board.outline {
            case .rectangle(let width, let height, let cornerRadius):
                // A radius left at the suggested value follows the board's size.
                let suggested = Board.suggestedCornerRadius(width: width, height: height)
                let followsSize = cornerRadius == suggested
                LengthField("Width", value: width) { width in
                    if let outline = board.resizedRectangle(width: width) { editor.perform(.setOutline(outline)) }
                }
                LengthField("Height", value: height) { height in
                    if let outline = board.resizedRectangle(height: height) { editor.perform(.setOutline(outline)) }
                }
                Toggle("Rounded corners", isOn: Binding(
                    get: { cornerRadius > .zero },
                    set: { rounded in
                        editor.perform(.setOutline(.rectangle(width: width, height: height, cornerRadius: rounded ? suggested : .zero)))
                    }
                ))
                if cornerRadius > .zero {
                    LengthField("Corner radius", value: cornerRadius) {
                        editor.perform(.setOutline(.rectangle(width: width, height: height, cornerRadius: $0)))
                    }
                    .help(followsSize ? "Sized to suit the board; changes with it until you set your own" : "Your own radius; turn rounded corners off and on again for the suggested one")
                }
            case .custom:
                LabeledContent("Size", value: "\(board.bounds.width.description) × \(board.bounds.height.description)")
            }
            LabeledContent("Outline") {
                HStack(spacing: Theme.Spacing.small) {
                    if case .custom = board.outline {
                        Button("Rectangle") {
                            editor.perform(.setOutline(.rectangle(width: board.bounds.width, height: board.bounds.height, cornerRadius: .zero)))
                        }
                        .help("Replace the imported outline with a rectangle of the same size")
                    }
                    Button("Import DXF…") { editor.importBoardOutline() }
                        .help("Use the outline, cutouts and holes from a DXF drawing")
                }
            }
        }
    }

    private var stackupSection: some View {
        Section {
            Picker("Copper layers", selection: Binding(
                get: { board.stackup.copperLayerCount },
                set: { count in
                    var stackup = board.stackup
                    stackup.copperLayerCount = count
                    editor.perform(.setStackup(stackup))
                }
            )) {
                ForEach(Stackup.supportedLayerCounts, id: \.self) { count in
                    Text("\(count)").tag(count)
                }
            }
            .pickerStyle(.segmented)
            // Not fixedSize: in a Form that widens the whole panel.
            .frame(maxWidth: 120)

            LengthField("Thickness", value: board.stackup.thickness) { thickness in
                var stackup = board.stackup
                stackup.thickness = thickness
                editor.perform(.setStackup(stackup))
            }

            LabeledContent("Color") {
                SolderMaskPicker(selection: board.solderMask) { mask in
                    if mask != board.solderMask { editor.perform(.setSolderMask(mask)) }
                }
            }

            Picker("Manufacturer", selection: Binding(
                get: { board.fabProfileID },
                set: { id in editor.perform(.setFabProfile(id)) }
            )) {
                Text("Any").tag(String?.none)
                ForEach(FabProfile.presets, id: \.id) { profile in
                    Text(profile.name).tag(Optional(profile.id))
                }
            }
        } header: {
            Text("Stackup and manufacturing")
        } footer: {
            Text(board.fabProfileID == nil
                ? "Choose your manufacturer to check the board against what they can build."
                : "The design is checked against this manufacturer's limits.")
        }
    }

    private var holesSection: some View {
        Section("Mounting holes") {
            ForEach(Array(board.holes.enumerated()), id: \.element.id) { index, hole in
                HStack {
                    Text("H\(index + 1)")
                        .fontWeight(.medium)
                    Text("\(hole.position.x.description), \(hole.position.y.description)  ⌀ \(hole.diameter.description)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        editor.perform(.removeMountingHoles([hole.id]))
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete hole H\(index + 1)")
                }
            }

            LengthField("Inset from edges", value: cornerInset) { cornerInset = $0 }
            LengthField("Diameter", value: cornerDiameter) { cornerDiameter = $0 }
            Toggle("Plated", isOn: $cornerPlated)
            Button(board.holes.isEmpty ? "Place 4 Corner Holes" : "Replace with 4 Corner Holes") {
                editor.perform(.placeCornerHoles(inset: cornerInset, diameter: cornerDiameter, plated: cornerPlated))
            }
        }
    }
}


/// Report a Problem, where it's easy to find: a pink card under the board's
/// settings, as on the web.
private struct ReportProblemCard: View {
    private let pink = Color(red: 0.945, green: 0.133, blue: 0.459)

    var body: some View {
        Button {
            Feedback.reportProblem()
        } label: {
            HStack(spacing: Theme.Spacing.regular) {
                Image(systemName: "ladybug")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pink)
                    .frame(width: 30, height: 30)
                    .background(pink.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Report a Problem").font(.callout.weight(.semibold))
                    Text("Something not right? Tell us; we read every report").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Spacing.small + 2)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(pink.opacity(0.35), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help("Start an email to the Solderbird team, with the app and macOS versions filled in")
    }
}
