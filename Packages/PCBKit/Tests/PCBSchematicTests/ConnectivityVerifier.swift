import Foundation
import PCBCore
@testable import PCBSchematic

/// Reads a schematic the way a person would, independently of the generator:
/// works out which pins the wires, labels and power symbols join, and
/// compares that with the design's nets.
///
/// Drawing rules: a wire joins everything at its end points and everything
/// whose connection point lies on it; labels with the same text are joined
/// (local labels only within their sheet); pins of one symbol at the same
/// spot are joined.
struct ConnectivityVerifier {
    struct Appearance {
        var sheet: Int
        var point: Point
    }

    let schematic: Schematic
    let design: Design
    private var parent: [Int] = []
    private var pointNodes: [String: Int] = [:]

    init(_ schematic: Schematic, _ design: Design) {
        self.schematic = schematic
        self.design = design
    }

    /// Problems found; empty when the drawing matches the design exactly.
    static func problems(_ schematic: Schematic, _ design: Design) -> [String] {
        var verifier = ConnectivityVerifier(schematic, design)
        return verifier.run()
    }

    /// Where each pin of each part is drawn, in sheet coordinates.
    static func pinAppearances(_ schematic: Schematic, _ design: Design) -> [PinReference: [Appearance]] {
        var result: [PinReference: [Appearance]] = [:]
        for (sheetIndex, sheet) in schematic.sheets.enumerated() {
            for placed in sheet.symbols {
                guard let part = design.part(placed.part), let symbol = design.symbol(of: part),
                      let unit = symbol.units.first(where: { $0.number == placed.unit }) else { continue }
                for pin in unit.pins {
                    result[PinReference(part: part.id, pad: pin.number), default: []].append(Appearance(sheet: sheetIndex, point: transform(pin.position, placed)))
                }
            }
        }
        return result
    }

    /// The documented placement transform, written out again here.
    static func transform(_ local: Point, _ placed: PlacedSymbol) -> Point {
        var p = local
        if placed.mirrored { p.x = -p.x }
        for _ in 0..<(placed.rotation.rawValue / 90) {
            p = Point(x: -p.y, y: p.x)
        }
        return placed.position + p
    }

    private mutating func node(_ sheet: Int, _ point: Point) -> Int {
        let key = "\(sheet):\(point.x.nanometers),\(point.y.nanometers)"
        if let existing = pointNodes[key] { return existing }
        parent.append(parent.count)
        pointNodes[key] = parent.count - 1
        return parent.count - 1
    }

    private mutating func newNode() -> Int {
        parent.append(parent.count)
        return parent.count - 1
    }

    private mutating func find(_ node: Int) -> Int {
        var node = node
        while parent[node] != node {
            parent[node] = parent[parent[node]]
            node = parent[node]
        }
        return node
    }

    private mutating func union(_ a: Int, _ b: Int) {
        let (ra, rb) = (find(a), find(b))
        if ra != rb { parent[ra] = rb }
    }

    private static func on(_ point: Point, _ a: Point, _ b: Point) -> Bool {
        let withinX = point.x >= min(a.x, b.x) && point.x <= max(a.x, b.x)
        let withinY = point.y >= min(a.y, b.y) && point.y <= max(a.y, b.y)
        guard withinX && withinY else { return false }
        // Collinear: cross product is zero.
        let cross = Double((b.x - a.x).nanometers) * Double((point.y - a.y).nanometers) - Double((b.y - a.y).nanometers) * Double((point.x - a.x).nanometers)
        return abs(cross) < 1
    }

    private mutating func run() -> [String] {
        var problems: [String] = []
        let appearances = Self.pinAppearances(schematic, design)
        let netOf = Dictionary(design.nets.flatMap { net in net.pins.map { ($0, net.id) } }, uniquingKeysWith: { first, _ in first })
        let netName = Dictionary(uniqueKeysWithValues: design.nets.map { ($0.id, $0.name) })
        func describe(_ pin: PinReference) -> String {
            "\(design.part(pin.part)?.reference ?? "?").\(pin.pad)"
        }

        var globalLabels: [String: Int] = [:]
        var wireNodes: [(sheet: Int, wire: Wire, node: Int)] = []
        var labelNodes: [(label: NetLabel, node: Int)] = []
        for (sheetIndex, sheet) in schematic.sheets.enumerated() {
            var points: [Point] = []
            for list in appearances.values {
                points += list.filter { $0.sheet == sheetIndex }.map(\.point)
            }
            for wire in sheet.wires {
                let wireNode = newNode()
                wireNodes.append((sheetIndex, wire, wireNode))
                points += [wire.points.first!, wire.points.last!]
            }
            points += sheet.labels.map(\.position)
            for (sheetWire, wire, wireNode) in wireNodes where sheetWire == sheetIndex {
                for point in points where wire.segments.contains(where: { Self.on(point, $0.0, $0.1) }) {
                    union(wireNode, node(sheetIndex, point))
                }
            }
            var localLabels: [String: Int] = [:]
            for label in sheet.labels {
                let labelNode = node(sheetIndex, label.position)
                labelNodes.append((label, labelNode))
                if label.isSheetWide {
                    if let other = globalLabels[label.name] { union(other, labelNode) } else { globalLabels[label.name] = labelNode }
                } else {
                    if let other = localLabels[label.name] { union(other, labelNode) } else { localLabels[label.name] = labelNode }
                }
            }
        }

        // Which net each connected group carries.
        var groupNets: [Int: Set<ID<Net>>] = [:]
        for (pin, list) in appearances {
            guard let net = netOf[pin] else { continue }
            for appearance in list {
                groupNets[find(node(appearance.sheet, appearance.point)), default: []].insert(net)
            }
        }

        for net in design.nets {
            var roots: [Set<Int>] = []
            for pin in net.pins {
                guard let list = appearances[pin], !list.isEmpty else {
                    problems.append("\(net.name): pin \(describe(pin)) isn't drawn")
                    continue
                }
                roots.append(Set(list.map { find(node($0.sheet, $0.point)) }))
            }
            guard let first = roots.first else { continue }
            let common = roots.dropFirst().reduce(first) { $0.intersection($1) }
            if common.isEmpty && roots.count > 1 {
                problems.append("\(net.name): pins aren't all connected (\(net.pins.map(describe).joined(separator: ", ")))")
            }
            for root in common {
                let nets = groupNets[root] ?? []
                if nets.count > 1 {
                    let names = nets.compactMap { netName[$0] }.sorted()
                    problems.append("\(net.name): shorted to \(names.filter { $0 != net.name }.joined(separator: ", "))")
                }
            }
        }

        // Pins left off every net must stay unconnected.
        for (pin, list) in appearances where netOf[pin] == nil {
            for appearance in list {
                let root = find(node(appearance.sheet, appearance.point))
                if let nets = groupNets[root], !nets.isEmpty {
                    // A stacked pin sharing a spot with a connected pin is fine.
                    let stacked = appearances.contains { other, otherList in
                        other.part == pin.part && netOf[other] != nil && otherList.contains { $0.sheet == appearance.sheet && $0.point == appearance.point }
                    }
                    if !stacked {
                        problems.append("unconnected pin \(describe(pin)) touches \(nets.compactMap { netName[$0] }.sorted())")
                    }
                }
            }
        }

        // Wires and labels must carry the net they're joined to.
        for (_, wire, wireNode) in wireNodes {
            if let nets = groupNets[find(wireNode)], !nets.isEmpty, nets != [wire.net] {
                problems.append("wire tagged \(netName[wire.net] ?? "?") joins \(nets.compactMap { netName[$0] }.sorted())")
            }
        }
        for (label, labelNode) in labelNodes {
            if let nets = groupNets[find(labelNode)], !nets.isEmpty, nets != [label.net] {
                problems.append("label \(label.name) joins \(nets.compactMap { netName[$0] }.sorted())")
            }
            if netName[label.net] != label.name && !(netName[label.net] ?? "").isEmpty {
                problems.append("label \(label.name) is on net \(netName[label.net] ?? "?")")
            }
        }
        return problems
    }
}
