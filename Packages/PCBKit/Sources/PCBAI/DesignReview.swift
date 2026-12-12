import Foundation
import PCBCore
import PCBLibrary
import PCBRules

/// The checks run on the board after Claude works on it, and the request
/// that hands what they find back to Claude to fix.
public enum DesignReview {
    /// The problems on `design`: board, placement, design rules, electrical
    /// rules, design guidelines and, with `unrouted`, connections the router
    /// couldn't make.
    /// The same message from several places is listed once.
    public static func findings(in design: Design, unrouted: Bool = true, knowledge: [String: ComponentKnowledge] = PartLibrary.builtIn.knowledge) -> [String] {
        let checker = DesignRuleChecker(profile: FabProfile.presets.first { $0.id == design.board.fabProfileID })
        var findings = design.board.validate().map(\.message)
        findings += design.placementIssues().map { $0.message(in: design) }
        findings += checker.check(design).violations.filter { $0.kind != .unrouted }.map(\.message)
        if !design.nets.isEmpty {
            findings += ElectricalRuleChecker(knowledge: knowledge).check(design).filter { $0.severity == .error }.map(\.message)
            findings += DesignGuidelines.check(design, knowledge: knowledge).map(\.text)
        }
        // A part with pins left out of a wired circuit: forgotten.
        if !design.nets.isEmpty {
            var connected = Set<ID<Part>>()
            for net in design.nets { for pin in net.pins { connected.insert(pin.part) } }
            for part in design.parts where !connected.contains(part.id) {
                let prefix = part.reference.prefix { $0.isLetter }.uppercased()
                guard !["H", "MH", "FID", "LOGO", "G", "REF"].contains(prefix),
                      let pads = design.footprint(of: part)?.pads, pads.contains(where: { !$0.number.isEmpty })
                else { continue }
                findings.append("\(part.reference) isn't connected to anything. Wire it into the circuit, or remove it if it isn't needed.")
            }
        }
        if unrouted {
            let lines = Dictionary(grouping: checker.ratsnest(for: design), by: \.net)
            for (net, lines) in lines.sorted(by: { $0.value.count > $1.value.count }) {
                let pins = lines.map { "\(reference($0.from, in: design))–\(reference($0.to, in: design))" }.joined(separator: ", ")
                findings.append("\(design.net(net)?.name ?? "A net") isn't fully routed: \(pins).")
            }
        }
        var seen = Set<String>()
        return findings.filter { seen.insert($0).inserted }
    }

    private static func reference(_ pin: PinReference, in design: Design) -> String {
        "\(design.part(pin.part)?.reference ?? "?").\(pin.pad)"
    }

    /// What Claude is asked to fix.
    public static func request(for findings: [String]) -> String {
        """
        Double-check your work. After your change, the checks find these problems on the board:
        \(findings.map { "- \($0)" }.joined(separator: "\n"))
        Fix what you can: move parts apart or onto the board, correct the wiring, add what a guideline asks for, or make room where a connection couldn't be routed. Change nothing else. If something can't be fixed or a guideline doesn't apply, say why in a note.
        """
    }
}
