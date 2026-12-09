import Foundation
import PCBCore
import Testing
@testable import PCBImport

struct OutlineTests {
    @Test func rectangleFromLinesInAnyOrderAndDirection() throws {
        var generator = SeededGenerator(state: 42)
        let corners: [(Double, Double)] = [(0, 0), (200, 0), (200, 100), (0, 100)]
        for _ in 0..<20 {
            var sketch = DXFSketch()
            for index in (0..<4).shuffled(using: &generator) {
                var (a, b) = (corners[index], corners[(index + 1) % 4])
                if Bool.random(using: &generator) { swap(&a, &b) }
                sketch.line(a.0, a.1, b.0, b.1)
            }
            let result = try sketch.importBoard()
            #expect(result.outline.isClosed)
            #expect(result.outline.segments.count == 4)
            #expect(result.outline.area == 20_000)
            #expect(result.outline.bounds == Rect(origin: .zero, width: .mm(200), height: .mm(100)))
            #expect(result.warnings.isEmpty)
            #expect(result.cutouts.isEmpty && result.holes.isEmpty)
        }
    }

    @Test func roundedRectangleKeepsExactArcs() throws {
        // 100 × 50 with 5 mm corners, lines and arcs written out of order.
        var sketch = DXFSketch()
        sketch.arc(center: (95, 45), radius: 5, from: 0, to: 90)
        sketch.line(5, 0, 95, 0)
        sketch.arc(center: (5, 5), radius: 5, from: 180, to: 270)
        sketch.line(100, 45, 100, 5)
        sketch.arc(center: (95, 5), radius: 5, from: 270, to: 360)
        sketch.line(5, 50, 95, 50)
        sketch.arc(center: (5, 45), radius: 5, from: 90, to: 180)
        sketch.line(0, 5, 0, 45)

        let result = try sketch.importBoard()
        #expect(result.outline.isClosed)
        #expect(result.outline.arcCount == 4)
        #expect(result.outline.lineCount == 4)
        let expected = 100 * 50 - (4 - Double.pi) * 25
        #expect(isClose(result.outline.area, expected, within: 1e-6))
        #expect(result.outline.bounds == Rect(origin: .zero, width: .mm(100), height: .mm(50)))
        let centers = Set(result.outline.segments.compactMap { segment -> Point? in
            if case .arc(let center, _, _) = segment { center } else { nil }
        })
        #expect(centers == [.mm(95, 45), .mm(5, 5), .mm(95, 5), .mm(5, 45)])
        #expect(result.warnings.isEmpty)
    }

    @Test func lightweightPolylineBulgesBecomeArcs() throws {
        // A slot: two straight sides joined by half circles bulging outward.
        var sketch = DXFSketch()
        sketch.lwpolyline([(0, 0, 0), (100, 0, 1), (100, 40, 0), (0, 40, 1)], closed: true)
        let result = try sketch.importBoard()
        #expect(result.outline.arcCount == 2)
        #expect(isClose(result.outline.area, 100 * 40 + .pi * 20 * 20, within: 1e-6))
        // The flattened bounds may cut the arcs' extremes by a few µm.
        #expect(isClose(result.outline.bounds, Rect(origin: .zero, width: .mm(140), height: .mm(40)), within: .mm(0.01)))
        // Moved right by the left half circle's 20 mm.
        #expect(result.drawingOrigin == .mm(-20, 0))
    }

    @Test func negativeBulgeIsClockwise() throws {
        // Same slot traced clockwise; the importer turns it counter-clockwise.
        var sketch = DXFSketch()
        sketch.lwpolyline([(0, 40, 0), (100, 40, -1), (100, 0, 0), (0, 0, -1)], closed: true)
        let result = try sketch.importBoard()
        #expect(isClose(result.outline.area, 100 * 40 + .pi * 20 * 20, within: 1e-6))
        #expect(result.drawingOrigin == .mm(-20, 0))
        #expect(isClose(result.outline.bounds.width.millimeters, 140, within: 0.01))
    }

    @Test func r12PolylineWithVertices() throws {
        var sketch = DXFSketch(units: nil)
        sketch.polyline([(0, 0, 0), (60, 0, 0), (60, 30, 0), (0, 30, 0)], closed: true)
        let result = try sketch.importBoard(unitOverride: .millimeters)
        #expect(result.outline.area == 1800)
        #expect(result.warnings.isEmpty)
    }

    @Test func offsetDrawingIsMovedToOrigin() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 1000, y: -500, width: 80, height: 60)
        sketch.circle(center: (1010, -490), radius: 1.5)
        sketch.rectangle(x: 1040, y: -480, width: 20, height: 10)
        let result = try sketch.importBoard()
        #expect(result.outline.bounds.min == .zero)
        #expect(result.outline.bounds.max == .mm(80, 60))
        #expect(result.drawingOrigin == .mm(1000, -500))
        #expect(result.holes.map(\.position) == [.mm(10, 10)])
        #expect(result.cutouts.count == 1)
        #expect(result.cutouts.first?.bounds == Rect(.mm(40, 20), .mm(60, 30)))
    }

    @Test func mirroredExtrusionFlipsArcs() throws {
        // The top-right corner of a rounded rectangle, and a hole, written the
        // way some tools do for geometry drawn from below: extrusion
        // (0, 0, -1), so X and the turning direction are mirrored.
        func sketch(mirrored: Bool) -> DXFSketch {
            var sketch = DXFSketch()
            sketch.line(0, 0, 100, 0)
            sketch.line(100, 0, 100, 45)
            sketch.line(95, 50, 0, 50)
            sketch.line(0, 50, 0, 0)
            if mirrored {
                sketch.arc(center: (-95, 45), radius: 5, from: 90, to: 180, mirrored: true)
                sketch.circle(center: (-10, 10), radius: 1.6, mirrored: true)
            } else {
                sketch.arc(center: (95, 45), radius: 5, from: 0, to: 90)
                sketch.circle(center: (10, 10), radius: 1.6)
            }
            return sketch
        }
        let expected = try sketch(mirrored: false).importBoard()
        let result = try sketch(mirrored: true).importBoard()
        #expect(result.warnings.isEmpty)
        #expect(isClose(result.outline.area, 5000 - (1 - .pi / 4) * 25, within: 1e-6))
        #expect(isClose(result.outline.area, expected.outline.area, within: 1e-9))
        #expect(result.outline.bounds == expected.outline.bounds)
        let arcCenters = result.outline.segments.compactMap { segment -> Point? in
            if case .arc(let center, _, _) = segment { center } else { nil }
        }
        #expect(arcCenters == [.mm(95, 45)])
        #expect(result.holes.map(\.position) == [.mm(10, 10)])
    }

    @Test func circularBoard() throws {
        var sketch = DXFSketch()
        sketch.circle(center: (0, 0), radius: 30)
        let result = try sketch.importBoard()
        #expect(result.outline == .circle(center: .mm(30, 30), radius: .mm(30)))
        #expect(result.holes.isEmpty)
    }

    @Test func circleFromTwoHalfArcsIsAHole() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 50, height: 50)
        sketch.arc(center: (25, 25), radius: 1.5, from: 0, to: 180)
        sketch.arc(center: (25, 25), radius: 1.5, from: 180, to: 360)
        let result = try sketch.importBoard()
        #expect(result.holes.count == 1)
        #expect(result.holes.first?.position == .mm(25, 25))
        #expect(result.holes.first?.diameter == .mm(3))
    }
}

struct HoleAndCutoutTests {
    /// The worked example from the plan: 200 × 100 mm, four 3.2 mm holes
    /// 10 mm from the edges.
    @Test func closedPolylineWithCornerHoles() throws {
        var sketch = DXFSketch()
        sketch.lwpolyline([(0, 0, 0), (200, 0, 0), (200, 100, 0), (0, 100, 0)], closed: true)
        for (x, y) in [(10.0, 10.0), (190, 10), (190, 90), (10, 90)] {
            sketch.circle(center: (x, y), radius: 1.6)
        }
        let result = try sketch.importBoard()
        #expect(result.outline.area == 20_000)
        #expect(result.cutouts.isEmpty)
        #expect(result.holes.count == 4)
        #expect(Set(result.holes.map(\.position)) == Set(Board.rectangular(width: .mm(200), height: .mm(100)).cornerHolePositions(inset: .mm(10))))
        #expect(result.holes.allSatisfy { $0.diameter == .mm(3.2) && !$0.plated })
        #expect(result.warnings.isEmpty)

        let board = result.board
        #expect(board.bounds == Rect(origin: .zero, width: .mm(200), height: .mm(100)))
        #expect(board.holes.count == 4)
    }

    @Test func largeCircleIsACutout() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 200, height: 100)
        sketch.circle(center: (100, 50), radius: 20)
        sketch.circle(center: (20, 20), radius: 4) // exactly the 8 mm limit
        let result = try sketch.importBoard()
        #expect(result.cutouts == [.circle(center: .mm(100, 50), radius: .mm(20))])
        #expect(result.holes.map(\.diameter) == [.mm(8)])

        let withLargerHoles = try sketch.importBoard(options: DXFImportOptions(maxHoleDiameter: .mm(50)))
        #expect(withLargerHoles.cutouts.isEmpty)
        #expect(withLargerHoles.holes.count == 2)
    }

    @Test func shapesOutsideAndNestedAreIgnored() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 100, height: 100)
        sketch.rectangle(x: 20, y: 20, width: 40, height: 40) // cutout
        sketch.circle(center: (40, 40), radius: 2) // inside the cutout
        sketch.circle(center: (150, 50), radius: 2) // outside the board
        let result = try sketch.importBoard()
        #expect(result.cutouts.count == 1)
        #expect(result.holes.isEmpty)
        #expect(result.warnings.contains("Ignored 1 shape inside a cutout."))
        #expect(result.warnings.contains("Ignored 1 closed shape outside the board outline."))
    }

    @Test func duplicateGeometryIsIgnoredWithAWarning() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 100, height: 50)
        sketch.line(100, 0, 0, 0) // the bottom edge again, reversed
        sketch.lwpolyline([(0, 0, 0), (100, 0, 0), (100, 50, 0), (0, 50, 0)], closed: true)
        let result = try sketch.importBoard()
        #expect(result.outline.area == 5000)
        #expect(result.cutouts.isEmpty)
        #expect(result.warnings.contains("Ignored 1 duplicate segment."))
        #expect(result.warnings.contains("Ignored 1 closed shape drawn twice."))
    }
}

struct UnitTests {
    @Test func inchesAreConverted() throws {
        var sketch = DXFSketch(units: 1)
        sketch.rectangle(x: 0, y: 0, width: 4, height: 2)
        sketch.circle(center: (0.25, 0.25), radius: 0.0625)
        let result = try sketch.importBoard()
        #expect(result.detectedUnit == .inches)
        #expect(result.unit == .inches)
        #expect(result.outline.bounds.max == Point(x: .inch(4), y: .inch(2)))
        #expect(result.outline.bounds.max == .mm(101.6, 50.8))
        #expect(result.holes.first?.position == .mm(6.35, 6.35))
        #expect(result.holes.first?.diameter == .mm(3.175))
        #expect(result.warnings.isEmpty)
    }

    @Test func unitlessAssumesMillimetersAndSaysSo() throws {
        var sketch = DXFSketch(units: 0)
        sketch.rectangle(x: 0, y: 0, width: 50, height: 20)
        let result = try sketch.importBoard()
        #expect(result.detectedUnit == .unitless)
        #expect(result.unit == .millimeters)
        #expect(result.outline.bounds.max == .mm(50, 20))
        #expect(result.warnings == ["The DXF doesn't say which unit it uses; assuming millimeters."])
    }

    @Test func overrideReplacesTheFileUnit() throws {
        var sketch = DXFSketch(units: 0)
        sketch.rectangle(x: 0, y: 0, width: 2000, height: 1000)
        let result = try sketch.importBoard(unitOverride: .mils)
        #expect(result.detectedUnit == .unitless)
        #expect(result.unit == .mils)
        #expect(result.outline.bounds.max == .mm(50.8, 25.4))
        #expect(result.warnings.isEmpty)
    }

    @Test func implausibleSizeSuggestsAnotherUnit() throws {
        var sketch = DXFSketch(units: 6) // meters
        sketch.rectangle(x: 0, y: 0, width: 100, height: 50)
        let result = try sketch.importBoard()
        #expect(result.outline.bounds.max == .mm(100_000, 50_000))
        #expect(result.warnings.count == 1)
        #expect(result.warnings.first?.contains("meters") == true)
    }

    @Test func unitTable() {
        #expect(DXFUnit(rawValue: 4) == .millimeters)
        #expect(DXFUnit(rawValue: 9)?.millimetersPerUnit == 0.0254)
        #expect(DXFUnit(rawValue: 13)?.millimetersPerUnit == 0.001)
        #expect(DXFUnit(rawValue: 8)?.millimetersPerUnit == 25.4e-6)
        #expect(DXFUnit.unitless.millimetersPerUnit == nil)
    }
}

struct CurveTests {
    @Test func rationalSplineCircle() throws {
        // The standard exact NURBS circle: nine control points on a square,
        // corner weights √2/2, quadratic.
        let r = 50.0
        let w = 0.5.squareRoot()
        var sketch = DXFSketch()
        sketch.spline(
            degree: 2,
            knots: [0, 0, 0, 0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1, 1, 1],
            controlPoints: [(r, 0), (r, r), (0, r), (-r, r), (-r, 0), (-r, -r), (0, -r), (r, -r), (r, 0)],
            weights: [1, w, 1, w, 1, w, 1, w, 1],
            closed: true
        )
        let result = try sketch.importBoard()
        #expect(result.outline.isClosed)
        // Chords inside the true circle lose at most tolerance × perimeter.
        let exact = Double.pi * r * r
        #expect(result.outline.area < exact)
        #expect(result.outline.area > exact - 0.005 * 2 * .pi * r)
        #expect(result.outline.bounds.max.x.millimeters > 99.99)
        for point in result.outline.flattened() {
            let distance = point.distance(to: .mm(r, r)).millimeters
            #expect(isClose(distance, r, within: 1e-5))
        }
    }

    @Test func splineJoinedToLines() throws {
        // A cubic Bézier top edge whose control points are evenly spaced in X,
        // so y - 50 = 90·t(1 - t) over a linear X and the bump adds 1500 mm².
        var sketch = DXFSketch()
        sketch.line(0, 50, 0, 0)
        sketch.line(0, 0, 100, 0)
        sketch.line(100, 0, 100, 50)
        sketch.spline(
            degree: 3,
            knots: [0, 0, 0, 0, 1, 1, 1, 1],
            controlPoints: [(100, 50), (200.0 / 3, 80), (100.0 / 3, 80), (0, 50)]
        )
        let result = try sketch.importBoard()
        #expect(result.warnings.isEmpty)
        // Chords run inside the curve, losing up to tolerance × length.
        #expect(result.outline.area < 6500)
        #expect(isClose(result.outline.area, 6500, within: 0.005 * 130))
        #expect(isClose(result.outline.bounds.max.y.millimeters, 72.5, within: 0.005))
    }

    @Test func splineFromFitPointsOnly() throws {
        // Fit points on a circle; the curve through them should stay close.
        let points = (0..<12).map { index -> (Double, Double) in
            let angle = Double(index) * .pi / 6
            return (30 * cos(angle), 30 * sin(angle))
        }
        var sketch = DXFSketch()
        sketch.fitSpline(points, closed: true)
        let result = try sketch.importBoard()
        #expect(isClose(result.outline.area, .pi * 900, within: .pi * 900 * 0.01))
    }

    @Test func ellipseOutline() throws {
        var sketch = DXFSketch()
        sketch.ellipse(center: (0, 0), majorAxis: (40, 0), ratio: 0.5)
        let result = try sketch.importBoard()
        #expect(result.outline.area < .pi * 40 * 20)
        #expect(isClose(result.outline.area, .pi * 40 * 20, within: 0.005 * 200))
        #expect(result.outline.bounds.max == .mm(80, 40))
    }

    /// Hostile files can't crash the import: numbers that aren't numbers are
    /// ignored, and an absurdly flat ellipse is sampled a bounded number of
    /// times.
    @Test func hostileNumbersDontCrash() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 100, height: 50)
        sketch.line(.nan, 0, .infinity, 1e300)
        sketch.ellipse(center: (10, 10), majorAxis: (1e8, 0), ratio: 1e-15)
        _ = try? sketch.importBoard()
    }
}

struct ImportProblemTests {
    @Test func danglingSegmentsAreReported() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 100, height: 50)
        sketch.line(100, 50, 120, 70) // sticks out of a corner
        sketch.line(10, 10, 20, 10) // floats inside
        let result = try sketch.importBoard()
        #expect(result.outline.area == 5000)
        #expect(result.warnings == ["Ignored 2 segments that don't form a closed shape."])
    }

    @Test func endsWithinToleranceAreJoined() throws {
        // Corners off by 2 µm, as when coordinates are rounded on export.
        var sketch = DXFSketch()
        sketch.line(0, 0, 100, 0)
        sketch.line(100.002, 0, 100, 50)
        sketch.line(100, 50.002, 0, 50)
        sketch.line(0.002, 50, 0, 0.001)
        let result = try sketch.importBoard()
        #expect(result.outline.isClosed)
        #expect(result.warnings.isEmpty)

        let strict = try? sketch.importBoard(options: DXFImportOptions(joinTolerance: .nm(500)))
        #expect(strict == nil)
    }

    @Test func noClosedOutline() {
        var sketch = DXFSketch()
        sketch.line(0, 0, 100, 0)
        sketch.line(100, 0, 100, 50)
        sketch.line(100, 50, 0, 50)
        #expect(throws: DXFImportError.noClosedOutline(openSegments: 3)) {
            try sketch.importBoard()
        }
        let message = DXFImportError.noClosedOutline(openSegments: 3).localizedDescription
        #expect(message.hasPrefix("The DXF has no closed outline"))
    }

    @Test func emptyDrawing() {
        #expect(throws: DXFImportError.noGeometry) {
            try DXFSketch().importBoard()
        }
    }

    @Test func layerFilter() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: -10, y: -10, width: 300, height: 200, layer: "Frame")
        sketch.rectangle(x: 0, y: 0, width: 200, height: 100, layer: "Outline")
        sketch.circle(center: (10, 10), radius: 1.6, layer: "Holes")
        sketch.line(0, -5, 200, -5, layer: "Dimensions")

        let everything = try sketch.importBoard()
        #expect(everything.layers == ["Dimensions", "Frame", "Holes", "Outline"])
        #expect(everything.outline.bounds.max == .mm(300, 200))

        let filtered = try sketch.importBoard(options: DXFImportOptions(layers: ["Outline", "Holes"]))
        #expect(filtered.outline.bounds.max == .mm(200, 100))
        #expect(filtered.holes.map(\.position) == [.mm(10, 10)])
        #expect(filtered.warnings.isEmpty)
        #expect(filtered.layers == everything.layers)

        #expect(throws: DXFImportError.noGeometry) {
            try sketch.importBoard(options: DXFImportOptions(layers: ["Nothing"]))
        }
    }

    @Test func blockReferencesAreReported() throws {
        var sketch = DXFSketch()
        sketch.rectangle(x: 0, y: 0, width: 100, height: 50)
        sketch.insert(block: "M3_HOLE", at: (10, 10))
        sketch.insert(block: "M3_HOLE", at: (90, 10))
        let result = try sketch.importBoard()
        #expect(result.warnings == ["Ignored 2 block references. Explode blocks in your CAD tool to import their geometry."])
    }
}
