import Foundation
import Testing
@testable import PCBCore

struct TriangulationTests {
    // MARK: Simple shapes

    @Test func square() {
        let square = rectangle(0, 0, 10, 10)
        let indices = Triangulation.triangulate([square])
        #expect(indices.count == 6)
        expectValid(indices, rings: [square], area: 100)
    }

    @Test func clockwiseInputStillGivesCounterClockwiseTriangles() {
        let square = Array(rectangle(0, 0, 10, 10).reversed())
        let indices = Triangulation.triangulate([square])
        expectValid(indices, rings: [square], area: 100)
    }

    @Test func concaveLShape() {
        let shape: [SIMD2<Double>] = [[0, 0], [20, 0], [20, 5], [5, 5], [5, 20], [0, 20]]
        let indices = Triangulation.triangulate([shape])
        #expect(indices.count == 3 * (shape.count - 2))
        expectValid(indices, rings: [shape], area: 20 * 5 + 5 * 15)
    }

    @Test(arguments: [false, true])
    func squareWithHole(holeClockwise: Bool) {
        let outer = rectangle(0, 0, 10, 10)
        var hole = rectangle(3, 3, 7, 7)
        if holeClockwise { hole.reverse() }
        let indices = Triangulation.triangulate([outer, hole])
        expectValid(indices, rings: [outer, hole], area: 100 - 16)
        expectNotCovered([[5, 5], [3.5, 6.5], [6.9, 3.1]], indices: indices, rings: [outer, hole])
    }

    @Test func roundedRectangle() {
        let contour = Contour.rectangle(Rect(origin: .zero, width: .mm(80), height: .mm(50)), cornerRadius: .mm(8))
        let ring = millimeters(contour.flattened(tolerance: .mm(0.0002)))
        #expect(ring.count > 300)
        let indices = Triangulation.triangulate([ring])
        #expect(indices.count == 3 * (ring.count - 2))
        expectValid(indices, rings: [ring], area: polygonArea(ring))
        // The flattened polygon is within tolerance of the true shape.
        #expect(abs(polygonArea(ring) - contour.area) < 0.02)
    }

    @Test func cm5ExampleBoard() {
        let board = Design.Examples.cm5MotorController.board
        let outer = millimeters(board.outline.contour.flattened(tolerance: .mm(0.02)))
        let holes = board.holes.map {
            millimeters(Contour.circle(center: $0.position, radius: $0.diameter / 2).flattened(tolerance: .mm(0.02)))
        }
        let rings = [outer] + holes
        let indices = Triangulation.triangulate(rings)
        let expected = polygonArea(outer) - holes.map(polygonArea).reduce(0, +)
        expectValid(indices, rings: rings, area: expected)
        let centers = board.holes.map { SIMD2($0.position.x.millimeters, $0.position.y.millimeters) }
        expectNotCovered(centers, indices: indices, rings: rings)
    }

    @Test func boardWithManyHolesAndCutouts() {
        let outer = millimeters(Contour.rectangle(Rect(origin: .zero, width: .mm(200), height: .mm(100)), cornerRadius: .mm(3)).flattened(tolerance: .mm(0.02)))
        var holes: [[SIMD2<Double>]] = []
        var centers: [SIMD2<Double>] = []
        for column in 0..<9 {
            for row in 0..<4 {
                let center = SIMD2(15 + Double(column) * 21, 15 + Double(row) * 23)
                centers.append(center)
                holes.append(circle(center: center, radius: 1.6 + Double(row) * 0.5, count: 24 + column))
            }
        }
        holes.append(rectangle(60, 40, 75, 52))
        holes.append([[150, 30], [170, 30], [170, 50], [165, 50], [165, 35], [150, 35]])
        let rings = [outer] + holes
        let indices = Triangulation.triangulate(rings)
        expectValid(indices, rings: rings, area: polygonArea(outer) - holes.map { abs(polygonArea($0)) }.reduce(0, +))
        expectNotCovered(centers + [[67, 46], [167, 45], [160, 32]], indices: indices, rings: rings)
    }

    @Test func randomStarPolygons() {
        var generator = SplitMix64(seed: 42)
        for _ in 0..<50 {
            let count = Int.random(in: 3...200, using: &generator)
            let star = (0..<count).map { index -> SIMD2<Double> in
                let angle = 2 * Double.pi * Double(index) / Double(count)
                let radius = Double.random(in: 1...100, using: &generator)
                return SIMD2(radius * cos(angle), radius * sin(angle))
            }
            let indices = Triangulation.triangulate([star])
            #expect(indices.count == 3 * (count - 2))
            expectValid(indices, rings: [star], area: polygonArea(star))
        }
    }

    @Test func randomStarsWithHoles() {
        var generator = SplitMix64(seed: 7)
        for _ in 0..<20 {
            let count = Int.random(in: 50...300, using: &generator)
            // Radii stay above 60, so holes within 50 of the center fit inside.
            let star = (0..<count).map { index -> SIMD2<Double> in
                let angle = 2 * Double.pi * Double(index) / Double(count)
                let radius = Double.random(in: 60...100, using: &generator)
                return SIMD2(radius * cos(angle), radius * sin(angle))
            }
            let holes = [
                circle(center: [-20, 0], radius: 8, count: 16),
                circle(center: [20, 0], radius: 8, count: 16),
                rectangle(-5, 20, 5, 30),
            ]
            let rings = [star] + holes
            let indices = Triangulation.triangulate(rings)
            expectValid(indices, rings: rings, area: polygonArea(star) - holes.map { abs(polygonArea($0)) }.reduce(0, +))
            expectNotCovered([[-20, 0], [20, 0], [0, 25]], indices: indices, rings: rings)
        }
    }

    // MARK: Degenerate input

    @Test func collinearAndDuplicatePoints() {
        let square: [SIMD2<Double>] = [[0, 0], [5, 0], [5, 0], [10, 0], [10, 0], [10, 5], [10, 10], [5, 10], [0, 10], [0, 10], [0, 5]]
        let indices = Triangulation.triangulate([square])
        expectValid(indices, rings: [square], area: 100)
    }

    @Test func holeWithDuplicatePoints() {
        let outer = rectangle(0, 0, 10, 10)
        let hole: [SIMD2<Double>] = [[4, 4], [4, 4], [6, 4], [6, 6], [6, 6], [4, 6]]
        let indices = Triangulation.triangulate([outer, hole])
        expectValid(indices, rings: [outer, hole], area: 96)
    }

    @Test func degenerateInputsTerminate() {
        let cases: [[[SIMD2<Double>]]] = [
            [],
            [[]],
            [[[1, 1]]],
            [[[0, 0], [1, 1]]],
            [[[0, 0], [0, 0], [0, 0]]],
            [[[0, 0], [1, 1], [2, 2], [3, 3]]], // Zero area.
            [[[0, 0], [10, 10], [10, 0], [0, 10]]], // Bow tie.
            [rectangle(0, 0, 10, 10), []], // Empty hole.
            [rectangle(0, 0, 10, 10), [[5, 5]]], // Single-point hole.
            [rectangle(0, 0, 10, 10), [[2, 2], [8, 8]]],
            [rectangle(0, 0, 10, 10), rectangle(0, 0, 10, 10)], // Hole fills the outline.
            [rectangle(0, 0, 10, 10), rectangle(20, 20, 30, 30)], // Hole outside.
            [rectangle(0, 0, 10, 10), rectangle(2, 2, 6, 6), rectangle(4, 4, 8, 8)], // Overlapping holes.
            [rectangle(0, 0, 10, 10), rectangle(0, 2, 4, 6)], // Hole touching the outline.
            [rectangle(0, 0, 10, 10), rectangle(2, 2, 5, 5), rectangle(5, 5, 8, 8)], // Holes touching at a corner.
            [[[0, 0], [.nan, 0], [1, 1]]],
            [[[0, 0], [.infinity, 0], [1, 1]]],
        ]
        for rings in cases {
            let indices = Triangulation.triangulate(rings)
            let vertexCount = rings.reduce(0) { $0 + $1.count }
            #expect(indices.count % 3 == 0)
            #expect(indices.allSatisfy { (0..<vertexCount).contains($0) })
        }
    }

    @Test func zeroAreaGivesNoRealTriangles() {
        let line: [SIMD2<Double>] = [[0, 0], [1, 1], [2, 2], [3, 3], [1, 1]]
        let indices = Triangulation.triangulate([line])
        #expect(abs(totalArea(indices, flat: line)) < 1e-12)
    }

    @Test func randomNoiseTerminates() {
        // Self-intersecting garbage exercises the cure and split passes.
        var generator = SplitMix64(seed: 3)
        for _ in 0..<100 {
            let count = Int.random(in: 3...60, using: &generator)
            let points = (0..<count).map { _ in
                SIMD2(Double(Int.random(in: 0...10, using: &generator)), Double(Int.random(in: 0...10, using: &generator)))
            }
            let indices = Triangulation.triangulate([points, circle(center: [5, 5], radius: 2, count: 6)])
            #expect(indices.allSatisfy { (0..<(count + 6)).contains($0) })
        }
    }

    // MARK: Performance

    @Test func largePolygonIsFast() {
        // A wavy 2,500-point outline with 50 holes of 50 points each: 5,000
        // vertices, about what a detailed imported outline produces.
        let outer = (0..<2500).map { index -> SIMD2<Double> in
            let angle = 2 * Double.pi * Double(index) / 2500
            let radius = 100 + 3 * sin(angle * 40)
            return SIMD2(radius * cos(angle), radius * sin(angle))
        }
        var holes: [[SIMD2<Double>]] = []
        for index in 0..<50 {
            let center = SIMD2(-63 + Double(index % 10) * 14, -35 + Double(index / 10) * 14)
            holes.append(circle(center: center, radius: 4, count: 50))
        }
        let rings = [outer] + holes

        let clock = ContinuousClock()
        var indices: [Int] = []
        let elapsed = clock.measure {
            indices = Triangulation.triangulate(rings)
        }
        print("Triangulated 5,000 vertices with 50 holes in \(elapsed)")
        // Generous so debug builds on slow CI machines pass.
        #expect(elapsed < .seconds(1))
        expectValid(indices, rings: rings, area: polygonArea(outer) - holes.map { abs(polygonArea($0)) }.reduce(0, +))
    }
}

// MARK: Helpers

func rectangle(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [SIMD2<Double>] {
    [[x0, y0], [x1, y0], [x1, y1], [x0, y1]]
}

func circle(center: SIMD2<Double>, radius: Double, count: Int) -> [SIMD2<Double>] {
    (0..<count).map { index in
        let angle = 2 * Double.pi * Double(index) / Double(count)
        return center + radius * SIMD2(cos(angle), sin(angle))
    }
}

func millimeters(_ points: [Point]) -> [SIMD2<Double>] {
    points.map { SIMD2($0.x.millimeters, $0.y.millimeters) }
}

/// Absolute shoelace area.
func polygonArea(_ ring: [SIMD2<Double>]) -> Double {
    abs(Triangulation.doubleSignedArea(ring)) / 2
}

/// Signed sum of triangle areas, positive for counter-clockwise triangles.
func totalArea(_ indices: [Int], flat: [SIMD2<Double>]) -> Double {
    stride(from: 0, to: indices.count, by: 3).reduce(0) { sum, start in
        sum + triangleArea(flat[indices[start]], flat[indices[start + 1]], flat[indices[start + 2]])
    }
}

func triangleArea(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double {
    ((b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y)) / 2
}

/// Indices in range, every triangle counter-clockwise and non-degenerate, and
/// the triangles exactly cover `area`.
func expectValid(_ indices: [Int], rings: [[SIMD2<Double>]], area: Double, sourceLocation: SourceLocation = #_sourceLocation) {
    let flat = rings.flatMap { $0 }
    #expect(indices.count % 3 == 0, sourceLocation: sourceLocation)
    #expect(indices.allSatisfy { flat.indices.contains($0) }, sourceLocation: sourceLocation)
    guard indices.allSatisfy({ flat.indices.contains($0) }) else { return }
    for start in stride(from: 0, to: indices.count, by: 3) {
        let signed = triangleArea(flat[indices[start]], flat[indices[start + 1]], flat[indices[start + 2]])
        #expect(signed >= 0, "triangle \(start / 3) is clockwise", sourceLocation: sourceLocation)
    }
    let total = totalArea(indices, flat: flat)
    #expect(abs(total - area) <= 1e-9 * max(1, area), "triangles cover \(total), expected \(area)", sourceLocation: sourceLocation)
}

/// None of `points` is inside any triangle.
func expectNotCovered(_ points: [SIMD2<Double>], indices: [Int], rings: [[SIMD2<Double>]], sourceLocation: SourceLocation = #_sourceLocation) {
    let flat = rings.flatMap { $0 }
    for point in points {
        for start in stride(from: 0, to: indices.count, by: 3) {
            let a = flat[indices[start]], b = flat[indices[start + 1]], c = flat[indices[start + 2]]
            let inside = triangleArea(a, b, point) > 0 && triangleArea(b, c, point) > 0 && triangleArea(c, a, point) > 0
            #expect(!inside, "\(point) is inside triangle \(start / 3)", sourceLocation: sourceLocation)
        }
    }
}

/// A small seeded generator, so random tests are repeatable.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
