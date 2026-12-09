import PCBCore

/// A connected pin on the sheet.
struct PinEnd {
    var sheet: Int
    var symbol: Int
    var key: PinKey
    var end: Point
    var outward: Direction
}

/// Which wires, pins and labels touch, following the same rules a reader of
/// the drawing would: things connect where an end point meets a pin, a label,
/// another end point or the middle of a wire; labels with the same name
/// connect (local ones only on their own sheet).
struct ConnectivityGraph {
    private var parent: [Int] = []
    /// Node of each pin end, keyed by pad.
    private(set) var pinNodes: [PinKey: Int] = [:]
    /// Label text reachable from each root, filled by `labelsByRoot()`.
    private var labelNodes: [(node: Int, name: String)] = []

    init(schematic: Schematic, context: SchematicContext) {
        let ends = schematic.pinEnds(context: context)
        var globalNames: [String: Int] = [:]
        for (sheetIndex, sheet) in schematic.sheets.enumerated() {
            var pointNodes: [Point: Int] = [:]
            func node(at point: Point) -> Int {
                if let existing = pointNodes[point] { return existing }
                let new = makeNode()
                pointNodes[point] = new
                return new
            }
            for end in ends where end.sheet == sheetIndex {
                pinNodes[end.key] = node(at: end.end)
            }
            // Every vertex of a wire belongs to it; other things join the wire
            // anywhere along it.
            var wireNodes: [Int] = []
            for wire in sheet.wires {
                let wireNode = makeNode()
                wireNodes.append(wireNode)
                if let first = wire.points.first { union(wireNode, node(at: first)) }
                if let last = wire.points.last { union(wireNode, node(at: last)) }
            }
            let attachPoints = Array(pointNodes.keys) + sheet.labels.map(\.position)
            for (wireIndex, wire) in sheet.wires.enumerated() {
                for point in attachPoints where Self.lies(point, on: wire) {
                    union(wireNodes[wireIndex], node(at: point))
                }
            }
            var localNames: [String: Int] = [:]
            for label in sheet.labels {
                let labelNode = node(at: label.position)
                labelNodes.append((labelNode, label.name))
                if label.isSheetWide {
                    if let existing = globalNames[label.name] { union(existing, labelNode) } else { globalNames[label.name] = labelNode }
                } else {
                    if let existing = localNames[label.name] { union(existing, labelNode) } else { localNames[label.name] = labelNode }
                }
            }
        }
    }

    static func lies(_ point: Point, on wire: Wire) -> Bool {
        wire.segments.contains { a, b in
            if a.x == b.x {
                return point.x == a.x && point.y >= min(a.y, b.y) && point.y <= max(a.y, b.y)
            }
            if a.y == b.y {
                return point.y == a.y && point.x >= min(a.x, b.x) && point.x <= max(a.x, b.x)
            }
            return point == a || point == b
        }
    }

    private mutating func makeNode() -> Int {
        parent.append(parent.count)
        return parent.count - 1
    }

    mutating func find(_ node: Int) -> Int {
        var root = node
        while parent[root] != root { root = parent[root] }
        var current = node
        while parent[current] != root {
            let next = parent[current]
            parent[current] = root
            current = next
        }
        return root
    }

    mutating func union(_ a: Int, _ b: Int) {
        let (ra, rb) = (find(a), find(b))
        if ra != rb { parent[max(ra, rb)] = min(ra, rb) }
    }

    /// Label names in each connected group.
    mutating func labelsByRoot() -> [Int: Set<String>] {
        var result: [Int: Set<String>] = [:]
        for (node, name) in labelNodes {
            result[find(node), default: []].insert(name)
        }
        return result
    }
}

extension Schematic {
    /// Where each connected pad is drawn.
    func pinEnds(context: SchematicContext) -> [PinEnd] {
        var result: [PinEnd] = []
        for (sheetIndex, sheet) in sheets.enumerated() {
            for (symbolIndex, symbol) in sheet.symbols.enumerated() {
                for terminal in context.terminals[UnitKey(part: symbol.part, unit: symbol.unit)] ?? [] {
                    let end = symbol.apply(to: terminal.local)
                    let outward = symbol.apply(to: Direction(terminal.orientation)).opposite
                    for key in terminal.keys.sorted() {
                        result.append(PinEnd(sheet: sheetIndex, symbol: symbolIndex, key: key, end: end, outward: outward))
                    }
                }
            }
        }
        return result
    }

    /// Labels any pin whose net isn't fully joined up, so the drawing always
    /// shows the design's connectivity. Returns how many labels it added.
    mutating func connectMissingPins(context: SchematicContext) -> Int {
        // A block too big for a page is cut in pieces: a net that stayed
        // inside it then has plain labels on several sheets, which don't
        // join. They become the flag-shaped kind that does.
        var labelSheets: [ID<Net>: Set<Int>] = [:]
        for (index, sheet) in sheets.enumerated() {
            for label in sheet.labels where !label.isSheetWide { labelSheets[label.net, default: []].insert(index) }
        }
        for index in sheets.indices {
            for labelIndex in sheets[index].labels.indices {
                let label = sheets[index].labels[labelIndex]
                if !label.isSheetWide, (labelSheets[label.net]?.count ?? 0) > 1 { sheets[index].labels[labelIndex].kind = .global }
            }
        }
        var graph = ConnectivityGraph(schematic: self, context: context)
        let labels = graph.labelsByRoot()
        let ends = Dictionary(pinEnds(context: context).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var added = 0
        for net in context.design.nets {
            guard let info = context.nets[net.id] else { continue }
            let keys = info.pins.sorted().filter { graph.pinNodes[$0] != nil }
            let roots = Set(keys.map { graph.find(graph.pinNodes[$0]!) })
            guard roots.count > 1 || info.kind.isPower else { continue }
            var labelled = Set(roots.filter { labels[$0]?.contains(info.name) == true })
            for key in keys {
                let root = graph.find(graph.pinNodes[key]!)
                guard !labelled.contains(root), let end = ends[key] else { continue }
                let kind: NetLabel.Kind = info.kind.powerStyle.map { .power($0) } ?? .global
                sheets[end.sheet].labels.append(NetLabel(kind: kind, name: info.name, net: net.id, position: end.end, direction: end.outward))
                labelled.insert(root)
                added += 1
            }
        }
        return added
    }

    /// Puts a dot wherever three or more wire ends or pins meet, or a wire
    /// end lands on the middle of another wire.
    mutating func updateJunctions(design: Design) {
        let context = SchematicContext(design: design)
        updateJunctions(context: context)
    }

    mutating func updateJunctions(context: SchematicContext) {
        let ends = pinEnds(context: context)
        for sheetIndex in sheets.indices {
            let sheet = sheets[sheetIndex]
            let pinPoints = Set(ends.filter { $0.sheet == sheetIndex }.map(\.end))
            var endCounts: [Point: Int] = [:]
            for wire in sheet.wires {
                if let first = wire.points.first { endCounts[first, default: 0] += 1 }
                if let last = wire.points.last { endCounts[last, default: 0] += 1 }
            }
            var junctions: [Point] = []
            for point in endCounts.keys.sorted(by: { ($0.x, $0.y) < ($1.x, $1.y) }) {
                var count = endCounts[point]! + (pinPoints.contains(point) ? 1 : 0)
                for wire in sheet.wires where wire.points.first != point && wire.points.last != point && ConnectivityGraph.lies(point, on: wire) {
                    count += 2
                }
                if count >= 3 { junctions.append(point) }
            }
            sheets[sheetIndex].junctions = junctions
        }
    }
}
