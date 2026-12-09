import Foundation
import PCBCore
import PCBRoute
import PCBRules

// Routes each board (by default the ones in Boards, real boards from the AI
// evaluations) from scratch, with the connectors turned out and the ground
// pours Start adds, and checks the
// result: every connection made and a clean design rule check. Exits with 1
// if any board falls short.
//
//     swift run -c release --package-path Tools/routebench routebench [--save folder] [board.json …]
//
// --save keeps each routed board there, under its own name (the web app's
// example boards are made this way).

var arguments = Array(CommandLine.arguments.dropFirst())
var saveFolder: URL?
if let index = arguments.firstIndex(of: "--save"), arguments.indices.contains(index + 1) {
    saveFolder = URL(filePath: arguments[index + 1])
    arguments.removeSubrange(index...index + 1)
}
let boards: [URL]
if arguments.isEmpty {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Boards").standardized
    boards = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "json" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
} else {
    boards = arguments.map { URL(filePath: $0) }
}

var failures = 0
print("board".padding(toLength: 24, withPad: " ", startingAt: 0), "routed     time   vias  DRC")
for url in boards {
    var design = try JSONDecoder().decode(Design.self, from: Data(contentsOf: url))
    design.tracks.removeAll { $0.origin == .ai }
    design.vias.removeAll { $0.origin == .ai }
    design.zones.removeAll { $0.origin == .ai }
    // As Start does: the AI's connectors at an edge face out or run along it.
    let turned = design.turnEdgeConnectorsOutward()
    let centered = design.centerEdgeConnectors()
    let roomForLabels = design.makeRoomForPinLabels()
    design.addGroundPours()
    let clock = ContinuousClock()
    let started = clock.now
    let result = await Autorouter().route(design)
    let elapsed = clock.now - started
    try result.edit.apply(to: &design)
    let report = DesignRuleChecker().check(design)
    // As Start does once the board is checked: each connector's pins labelled.
    design.texts.removeAll { $0.origin == .ai && $0.pin != nil }
    let labelled = design.labelConnectorPins()
    let wanted = design.parts.filter(Design.looksLikeConnector).reduce(0) { $0 + design.pinLabelTexts(for: $1).count }

    let statistics = result.statistics
    let name = url.deletingPathExtension().lastPathComponent
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    print(
        name.padding(toLength: 24, withPad: " ", startingAt: 0),
        "\(statistics.connections - result.unrouted.count)/\(statistics.connections)".padding(toLength: 9, withPad: " ", startingAt: 0),
        String(format: "%5.1fs", seconds),
        String(format: "%6d", statistics.viaCount),
        report.isClean ? " clean" : " \(report.violations.count) problems",
        (turned.isEmpty ? "" : " turned \(turned.joined(separator: ", "))") + (centered.isEmpty ? "" : " centered \(centered.joined(separator: ", "))")
            + (roomForLabels.isEmpty ? "" : " made room \(roomForLabels.joined(separator: ", "))") + " labels \(labelled)/\(wanted)"
    )
    let pads = Dictionary(design.padInstances().map { ($0.pin, $0) }, uniquingKeysWith: { first, _ in first })
    func describe(_ pin: PinReference) -> String {
        let reference = design.parts.first { $0.id == pin.part }?.reference ?? "?"
        guard let center = pads[pin]?.center else { return "\(reference).\(pin.pad)" }
        return "\(reference).\(pin.pad) (\(String(format: "%.2f, %.2f", center.x.millimeters, center.y.millimeters)))"
    }
    for connection in result.unrouted {
        let net = design.nets.first { $0.id == connection.net }?.name ?? "?"
        print("    unrouted \(net): \(describe(connection.from)) – \(describe(connection.to))")
    }
    for violation in report.violations where violation.kind != .unrouted {
        print("    \(violation.message)")
    }
    if let saveFolder {
        try FileManager.default.createDirectory(at: saveFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(design).write(to: saveFolder.appending(path: url.lastPathComponent))
    }
    if !result.unrouted.isEmpty || !report.isClean { failures += 1 }
}
exit(failures == 0 ? 0 : 1)
