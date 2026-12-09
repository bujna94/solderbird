import PCBCore

/// A uniform grid of bounding boxes for finding nearby shapes without testing
/// every pair. Boards are dense and fairly uniform, so a grid beats a tree here
/// and is simpler.
struct SpatialGrid {
    private let originX: Double
    private let originY: Double
    private let cellSize: Double
    private let columns: Int
    private let rows: Int
    private var cells: [[Int32]]
    /// Per-item marker so an item spanning several cells is reported once per
    /// query.
    private var seen: [UInt32]
    private var query: UInt32 = 0

    init(_ boxes: [Box]) {
        var extent = Box(minX: 0, minY: 0, maxX: 0, maxY: 0)
        if let first = boxes.first {
            extent = boxes.dropFirst().reduce(first) { $0.union($1) }
        }
        let width = max(extent.maxX - extent.minX, 1)
        let height = max(extent.maxY - extent.minY, 1)
        // About one cell per item, but never finer than 0.1 mm.
        let size = max((width * height / Double(max(boxes.count, 1))).squareRoot(), 100_000)
        originX = extent.minX
        originY = extent.minY
        cellSize = size
        columns = max(1, Int((width / size).rounded(.up)))
        rows = max(1, Int((height / size).rounded(.up)))
        cells = Array(repeating: [], count: columns * rows)
        seen = Array(repeating: 0, count: boxes.count)
        for (index, box) in boxes.enumerated() {
            let (c0, c1, r0, r1) = cellRange(box)
            guard c0 <= c1, r0 <= r1 else { continue }
            for row in r0...r1 {
                for column in c0...c1 {
                    cells[row * columns + column].append(Int32(index))
                }
            }
        }
    }

    private func cellRange(_ box: Box) -> (Int, Int, Int, Int) {
        func clamp(_ value: Double, _ limit: Int) -> Int {
            guard value.isFinite else { return value > 0 ? limit - 1 : 0 }
            return max(0, min(limit - 1, Int(value.rounded(.down))))
        }
        return (
            clamp((box.minX - originX) / cellSize, columns),
            clamp((box.maxX - originX) / cellSize, columns),
            clamp((box.minY - originY) / cellSize, rows),
            clamp((box.maxY - originY) / cellSize, rows)
        )
    }

    /// Calls `body` once with the index of every item whose cells overlap `box`.
    /// Candidates still need an exact test.
    mutating func forEachCandidate(in box: Box, _ body: (Int) -> Void) {
        query &+= 1
        if query == 0 {
            seen = Array(repeating: 0, count: seen.count)
            query = 1
        }
        let (c0, c1, r0, r1) = cellRange(box)
        for row in r0...r1 {
            for column in c0...c1 {
                for index in cells[row * columns + column] where seen[Int(index)] != query {
                    seen[Int(index)] = query
                    body(Int(index))
                }
            }
        }
    }
}
