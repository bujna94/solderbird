import Foundation
import PCBCore
import PCBLibrary
import PCBRules
import Testing
@testable import PCBRoute

/// Builds designs in code from the built-in library, for routing tests.
struct TestBoard {
    var design: Design

    init(width: Double = 50, height: Double = 40, layers: Int = 2) {
        design = Design(board: .rectangular(width: .mm(width), height: .mm(height)))
        design.board.stackup = Stackup(copperLayerCount: layers)
    }

    /// Places a library part and returns its ID.
    @discardableResult
    mutating func place(_ libraryID: String, at x: Double, _ y: Double, rotation: Double = 0, side: BoardSide = .top) -> ID<Part> {
        guard let part = PartLibrary.builtIn.part(id: libraryID) else {
            Issue.record("No library part \(libraryID)")
            return ID()
        }
        let id = ID<Part>()
        let placement = Placement(position: .mm(x, y), rotation: .degrees(rotation), side: side)
        do {
            try DesignEdit.place(part, at: placement, id: id).apply(to: &design)
        } catch {
            Issue.record("Couldn't place \(libraryID): \(error)")
        }
        return id
    }

    /// Joins pins into one net, named `name`, of class `netClass`.
    @discardableResult
    mutating func net(_ name: String, _ netClass: NetClass = .signal, _ pins: (ID<Part>, String)...) -> ID<Net> {
        let references = pins.map { PinReference(part: $0.0, pad: $0.1) }
        do {
            for pair in zip(references, references.dropFirst()) {
                try DesignEdit.connect(pair.0, pair.1).apply(to: &design)
            }
            guard let id = design.netsByPin[references[0]] else {
                Issue.record("Net \(name) wasn't created")
                return ID()
            }
            try DesignEdit.renameNet(id, to: name).apply(to: &design)
            try DesignEdit.setNetClass(id, netClass).apply(to: &design)
            return id
        } catch {
            Issue.record("Couldn't connect \(name): \(error)")
            return ID()
        }
    }

    func netID(_ name: String) -> ID<Net> {
        design.nets.first { $0.name == name }!.id
    }
}

/// What routing a design produced, checked by the design rule checker.
struct Routed {
    var result: RouteResult
    var design: Design
    var report: DRCReport

    /// Violations that involve the new copper: shorts, clearances, widths,
    /// via sizes, edges, holes and keepouts.
    var copperViolations: [DRCViolation] {
        let tracks = Set(result.tracks.map(\.id))
        let vias = Set(result.vias.map(\.id))
        return report.violations.filter { violation in
            violation.kind != .unrouted
                && (violation.tracks.contains(where: tracks.contains) || violation.vias.contains(where: vias.contains))
        }
    }

    var unroutedInReport: Int {
        report.violations(of: .unrouted).reduce(0) { $0 + ($1.missingConnections ?? 0) }
    }

    func tracks(of net: ID<Net>) -> [Track] {
        result.tracks.filter { $0.net == net }
    }
}

func route(_ design: Design, options: Autorouter.Options = .init(), nets: Set<ID<Net>>? = nil) async throws -> Routed {
    let result = await Autorouter(options: options).route(design, nets: nets)
    var routed = design
    try result.edit.apply(to: &routed)
    let report = DesignRuleChecker().check(routed)
    return Routed(result: result, design: routed, report: report)
}

/// Prints violations so a failing test says what went wrong.
func describe(_ violations: [DRCViolation]) -> String {
    violations.prefix(10).map { "\($0.kind): \($0.message) at \($0.location)" }.joined(separator: "\n")
}
