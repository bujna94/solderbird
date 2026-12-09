import PCBCore
import SwiftUI

/// Selected tracks and vias: their net, layer and sizes.
struct CopperInspector: View {
    let editor: EditorModel
    /// The selection this inspector was made for. Its fields change these,
    /// not whatever is selected by the time a field commits.
    let selectedTracks: Set<ID<Track>>
    let selectedVias: Set<ID<Via>>

    init(editor: EditorModel) {
        self.editor = editor
        selectedTracks = editor.selectedTracks
        selectedVias = editor.selectedVias
    }

    private var tracks: [Track] { editor.design.tracks.filter { selectedTracks.contains($0.id) } }
    private var vias: [Via] { editor.design.vias.filter { selectedVias.contains($0.id) } }

    /// The single net shared by the selection, if there is one.
    private var net: Net? {
        let nets = Set(tracks.map(\.net) + vias.map(\.net))
        guard nets.count == 1, let id = nets.first ?? nil else { return nil }
        return editor.design.net(id)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Selected", value: summary)
            }
            if let net {
                Section("Net") {
                    CommitTextField(title: "Name", value: net.name) { name in
                        // A field commits what was typed as the inspector
                        // goes away, and that can be because the copper did.
                        guard editor.design.net(net.id) != nil else { return }
                        editor.perform(.renameNet(net.id, to: name))
                    }
                    Picker("Class", selection: Binding(get: { net.netClass }, set: { editor.perform(.setNetClass(net.id, $0)) })) {
                        Text("Signal").tag(NetClass.signal)
                        Text("Power").tag(NetClass.power)
                        Text("Ground").tag(NetClass.ground)
                        Text("High current").tag(NetClass.highCurrent)
                        Text("Differential pair").tag(NetClass.differentialPair)
                    }
                    LabeledContent("Pins", value: "\(net.pins.count)")
                }
            }
            if !tracks.isEmpty {
                Section("Tracks") {
                    let widths = Set(tracks.map(\.width))
                    LengthField("Width", value: widths.count == 1 ? widths.first! : tracks[0].width) { width in
                        guard !tracks.isEmpty else { return }
                        editor.perform(.updateTracks(selectedTracks, name: "Change Track Width") { $0.width = width })
                    }
                    let layers = Set(tracks.map(\.layer))
                    Picker("Layer", selection: Binding(
                        get: { layers.count == 1 ? layers.first! : tracks[0].layer },
                        set: { layer in editor.perform(.updateTracks(selectedTracks, name: "Move to Layer") { $0.layer = layer }) }
                    )) {
                        let stackup = editor.design.board.stackup
                        ForEach(0..<stackup.copperLayerCount, id: \.self) { index in
                            Text(Theme.Board.layerName(CopperLayer(index: index), of: stackup)).tag(CopperLayer(index: index))
                        }
                    }
                    LabeledContent("Length", value: totalLength.description)
                }
            }
            if !vias.isEmpty {
                Section("Vias") {
                    LengthField("Drill", value: vias[0].drill) { drill in
                        guard !vias.isEmpty else { return }
                        editor.perform(.updateVias(selectedVias, name: "Change Via Drill") { $0.drill = drill })
                    }
                    LengthField("Diameter", value: vias[0].diameter) { diameter in
                        guard !vias.isEmpty else { return }
                        editor.perform(.updateVias(selectedVias, name: "Change Via Size") { $0.diameter = diameter })
                    }
                }
            }
            Section {
                Button("Delete", systemImage: "trash", role: .destructive) { editor.deleteSelection() }
                    .help("Delete (⌫)")
            }
        }
        .formStyle(.grouped)
    }

    private var summary: String {
        var parts: [String] = []
        if !tracks.isEmpty { parts.append(tracks.count == 1 ? "1 track" : "\(tracks.count) tracks") }
        if !vias.isEmpty { parts.append(vias.count == 1 ? "1 via" : "\(vias.count) vias") }
        return parts.joined(separator: ", ")
    }

    private var totalLength: Length {
        tracks.reduce(Length.zero) { $0 + $1.start.distance(to: $1.end) }
    }
}
