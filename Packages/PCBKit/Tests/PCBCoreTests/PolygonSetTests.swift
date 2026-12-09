import Foundation
import Testing
@testable import PCBCore

struct PolygonSetTests {
    // MARK: Boolean operations

    @Test func unionOfOverlappingSquares() {
        let union = square(0, 0, 10, 10).union(square(5, 5, 15, 15))
        #expect(union.polygons.count == 1)
        #expect(union.polygons[0].holes.isEmpty)
        #expect(abs(union.area - 175) < 1e-9)
        expectNormalized(union)
    }

    @Test func unionOfDisjointSquaresKeepsBoth() {
        let union = square(0, 0, 1, 1).union(square(5, 5, 6, 6))
        #expect(union.polygons.count == 2)
        #expect(abs(union.area - 2) < 1e-9)
    }

    @Test func differenceCreatesHole() {
        let frame = square(0, 0, 10, 10).subtracting(square(3, 3, 7, 7))
        #expect(frame.polygons.count == 1)
        #expect(frame.polygons[0].holes.count == 1)
        #expect(abs(frame.area - 84) < 1e-9)
        expectNormalized(frame)
        #expect(frame.bounds == Rect(.mm(0, 0), .mm(10, 10)))
    }

    @Test func islandInsideHoleIsItsOwnPolygon() {
        let shape = square(0, 0, 30, 30).subtracting(square(10, 10, 20, 20)).union(square(13, 13, 17, 17))
        #expect(shape.polygons.count == 2)
        let frame = shape.polygons.first { !$0.holes.isEmpty }
        let island = shape.polygons.first { $0.holes.isEmpty }
        #expect(frame?.holes.count == 1)
        #expect(abs((frame?.area ?? 0) - 800) < 1e-9)
        #expect(abs((island?.area ?? 0) - 16) < 1e-9)
        expectNormalized(shape)
    }

    @Test func intersection() {
        #expect(square(0, 0, 10, 10).intersection(square(20, 0, 30, 10)).isEmpty)
        #expect(square(0, 0, 10, 10).intersection(square(10, 0, 20, 10)).isEmpty, "edges touching have no area")
        let overlap = square(0, 0, 10, 10).intersection(square(5, 5, 15, 15))
        #expect(abs(overlap.area - 25) < 1e-9)
        #expect(overlap.bounds == Rect(.mm(5, 5), .mm(10, 10)))
    }

    @Test func symmetricDifference() {
        let xor = square(0, 0, 10, 10).symmetricDifference(square(5, 5, 15, 15))
        #expect(abs(xor.area - 150) < 1e-9)
        #expect(xor.polygons.count == 2)
    }

    @Test func emptyOperands() {
        let a = square(0, 0, 10, 10)
        let empty = PolygonSet()
        #expect(a.union(empty) == a)
        #expect(empty.union(a) == a)
        #expect(a.intersection(empty).isEmpty)
        #expect(a.subtracting(empty) == a)
        #expect(empty.subtracting(a).isEmpty)
        #expect(empty.area == 0)
        #expect(empty.bounds == nil)
        #expect(PolygonSet.union([PolygonSet]()).isEmpty)
    }

    @Test func unionOfManySets() {
        let squares = (0..<10).map { square(Double($0) * 5, 0, Double($0) * 5 + 10, 10) }
        let union = PolygonSet.union(squares)
        #expect(union.polygons.count == 1)
        #expect(abs(union.area - 550) < 1e-9)
    }

    @Test func ringsUnderFillRules() {
        let a = square(0, 0, 10, 10).rings[0]
        let b = square(5, 5, 15, 15).rings[0]
        #expect(abs(PolygonSet(rings: [a, b], fillRule: .evenOdd).area - 150) < 1e-9)
        #expect(abs(PolygonSet(rings: [a, b], fillRule: .nonZero).area - 175) < 1e-9)
        // A clockwise ring adds no positive winding.
        #expect(PolygonSet(rings: [Array(a.reversed())], fillRule: .positive).isEmpty)

        // A nested ring is a hole under even-odd whatever its direction.
        let inner = square(3, 3, 7, 7).rings[0]
        let frame = PolygonSet(rings: [a, inner])
        #expect(frame.polygons.count == 1)
        #expect(frame.polygons[0].holes.count == 1)
        #expect(abs(frame.area - 84) < 1e-9)
    }

    @Test func selfIntersectingRingIsSplit() {
        // A bow tie: two triangles meeting at (5, 5).
        let bowTie = PolygonSet(rings: [[.mm(0, 0), .mm(10, 10), .mm(10, 0), .mm(0, 10)]])
        #expect(bowTie.polygons.count == 2)
        #expect(abs(bowTie.area - 50) < 1e-9)
        expectNormalized(bowTie)
    }

    @Test func polygonInitOrientsRings() {
        let polygon = Polygon(outer: Array(square(0, 0, 10, 10).rings[0].reversed()), holes: [square(3, 3, 7, 7).rings[0]])
        #expect(signedArea(polygon.outer) > 0)
        #expect(signedArea(polygon.holes[0]) < 0)
        #expect(abs(polygon.area - 84) < 1e-9)
        #expect(abs(PolygonSet(polygons: [polygon, polygon]).area - 84) < 1e-9)
    }

    // MARK: Offsetting

    @Test func roundOffsetOfSquare() {
        let grown = square(0, 0, 10, 10).offset(by: .mm(1), join: .round, tolerance: .mm(0.001))
        // Each side moves out by 1, and each corner gains a quarter circle.
        let expected = 100 + 4 * 10 * 1 + Double.pi
        #expect(abs(grown.area - expected) < 0.01)
        #expect(grown.bounds == Rect(.mm(-1, -1), .mm(11, 11)))
        expectNormalized(grown)
    }

    @Test func miterAndSquareOffsets() {
        let base = square(0, 0, 10, 10)
        #expect(abs(base.offset(by: .mm(1), join: .miter).area - 144) < 1e-9)
        // A square join cuts each corner square at distance 1 from the corner,
        // removing a right triangle of area (√2 − 1)².
        let squared = base.offset(by: .mm(1), join: .square).area
        #expect(abs(squared - (144 - 4 * pow(2.0.squareRoot() - 1, 2))) < 1e-3)
    }

    @Test func negativeOffsetShrinks() {
        let base = square(0, 0, 10, 10)
        let shrunk = base.offset(by: .mm(-1))
        #expect(abs(shrunk.area - 64) < 1e-9)
        #expect(shrunk.bounds == Rect(.mm(1, 1), .mm(9, 9)))
        #expect(base.offset(by: .mm(-6)).isEmpty)
        #expect(base.offset(by: .zero) == base)
    }

    @Test func shrinkingSplitsANarrowNeck() {
        // Two 10 mm squares joined by a 1 mm wide bridge.
        let dumbbell = PolygonSet.union([square(0, 0, 10, 10), square(10, 4.5, 20, 5.5), square(20, 0, 30, 10)])
        #expect(dumbbell.polygons.count == 1)
        let shrunk = dumbbell.offset(by: .mm(-1))
        #expect(shrunk.polygons.count == 2)
        // Each 8 × 8 square keeps a sliver bulging toward where the bridge was.
        #expect(shrunk.area > 2 * 64)
        #expect(shrunk.area < 2 * 64 + 0.2)
    }

    @Test func offsetMovesHoleEdgesToo() {
        let frame = square(0, 0, 10, 10).subtracting(square(3, 3, 7, 7))
        let grown = frame.offset(by: .mm(1), tolerance: .mm(0.001))
        // The outer grows with round corners; the hole shrinks to 2 × 2 with
        // sharp corners.
        #expect(abs(grown.area - (100 + 40 + Double.pi - 4)) < 0.01)
        #expect(grown.polygons[0].holes.count == 1)
        #expect(frame.offset(by: .mm(2.5)).polygons[0].holes.isEmpty, "the hole closes up")
    }

    // MARK: Strokes

    @Test func straightStroke() {
        let track = PolygonSet.stroke(path: [.mm(0, 0), .mm(5, 0), .mm(10, 0)], width: .mm(1), tolerance: .mm(0.001))
        #expect(abs(track.area - (10 + Double.pi / 4)) < 0.005)
        #expect(track.polygons.count == 1)
    }

    @Test(arguments: [
        (PolygonSet.Cap.butt, 0.0),
        (PolygonSet.Cap.square, 1.0),
        (PolygonSet.Cap.round, Double.pi / 4),
    ])
    func bentStroke(cap: PolygonSet.Cap, capArea: Double) {
        // An L of 10 mm then 5 mm, 1 mm wide. The inner corner overlaps by a
        // 0.5 mm square and the outer corner is a quarter circle of radius 0.5.
        let path: [Point] = [.mm(-10, 0), .mm(0, 0), .mm(0, 5)]
        let track = PolygonSet.stroke(path: path, width: .mm(1), cap: cap, tolerance: .mm(0.001))
        let expected = 1 * 15 - 0.25 + Double.pi * 0.25 / 4 + capArea
        #expect(abs(track.area - expected) < 0.005)
        expectNormalized(track)
    }

    @Test func strokeOfSinglePointIsADot() {
        let dot = PolygonSet.stroke(path: [.mm(3, 3)], width: .mm(2), tolerance: .mm(0.001))
        #expect(abs(dot.area - Double.pi) < 0.01)
        #expect(PolygonSet.stroke(path: [.mm(0, 0), .mm(1, 0)], width: .zero).isEmpty)
        #expect(PolygonSet.stroke(path: [], width: .mm(1)).isEmpty)
    }

    @Test func crossingStrokesMerge() {
        let cross = PolygonSet.stroke(
            paths: [[.mm(-5, 0), .mm(5, 0)], [.mm(0, -5), .mm(0, 5)]],
            width: .mm(1), cap: .butt
        )
        #expect(cross.polygons.count == 1)
        #expect(abs(cross.area - 19) < 1e-6)
    }

    // MARK: Queries

    @Test func containmentWithHoles() {
        let frame = square(0, 0, 10, 10).subtracting(square(3, 3, 7, 7))
        #expect(frame.contains(.mm(1, 1)))
        #expect(!frame.contains(.mm(5, 5)), "inside the hole")
        #expect(!frame.contains(.mm(11, 5)))
        #expect(frame.contains(.mm(0, 5)), "on the outer edge")
        #expect(frame.contains(.mm(3, 5)), "on the hole's edge")
        #expect(frame.contains(.mm(10, 10)), "on a corner")
        #expect(!frame.contains(.mm(10, 10) + Point(x: .nm(1), y: .zero)))
    }

    @Test func distanceBetweenSeparatedShapes() {
        let a = square(0, 0, 10, 10)
        #expect(a.distance(to: square(13, 0, 20, 10)) == .mm(3))
        #expect(a.distance(to: square(0, 12.5, 10, 20)) == .mm(2.5))
        // Corner to corner: a 3-4-5 triangle.
        #expect(a.distance(to: square(13, 14, 20, 20)) == .mm(5))
        #expect(a.distance(to: square(10, 0, 20, 10)) == .zero, "touching")
        #expect(a.distance(to: square(5, 5, 20, 20)) == .zero, "overlapping")
        #expect(a.distance(to: square(2, 2, 4, 4)) == .zero, "inside")
        #expect(square(2, 2, 4, 4).distance(to: a) == .zero, "around")
        #expect(a.distance(to: PolygonSet()).nanometers == .max)
    }

    @Test func distanceToShapeInsideHole() {
        let frame = square(0, 0, 30, 30).subtracting(square(10, 10, 20, 20))
        let pad = square(14, 14, 16, 16)
        #expect(frame.distance(to: pad) == .mm(4))
        #expect(pad.distance(to: frame) == .mm(4))
        #expect(!frame.intersects(pad))
    }

    @Test func distanceIsSymmetricAcrossMany() {
        let pads = PolygonSet.union((0..<20).map { square(Double($0) * 3, 0, Double($0) * 3 + 1, 1) })
        let track = PolygonSet.stroke(path: [.mm(0, 3), .mm(60, 3)], width: .mm(0.5), cap: .butt)
        #expect(pads.distance(to: track) == .mm(1.75))
        #expect(track.distance(to: pads) == .mm(1.75))
    }

    @Test func intersects() {
        let a = square(0, 0, 10, 10)
        #expect(a.intersects(square(5, 5, 15, 15)))
        #expect(a.intersects(square(10, 0, 20, 10)), "touching edges")
        #expect(a.intersects(square(10, 10, 20, 20)), "touching corners")
        #expect(a.intersects(square(2, 2, 4, 4)), "contained")
        #expect(square(2, 2, 4, 4).intersects(a), "containing")
        #expect(!a.intersects(square(11, 0, 20, 10)))
        #expect(!a.intersects(PolygonSet()))
    }

    // MARK: Contours

    @Test func contourWithArcsMatchesItsArea() {
        let tolerance = Length.mm(0.001)
        let rounded = Contour.rectangle(Rect(origin: .zero, width: .mm(80), height: .mm(50)), cornerRadius: .mm(8))
        let set = PolygonSet(rounded, tolerance: tolerance)
        // Chords cut inside the arcs by at most the tolerance, along 2π·8 mm of arc.
        let maxLoss = 2 * Double.pi * 8 * tolerance.millimeters
        #expect(set.area <= rounded.area)
        #expect(rounded.area - set.area < maxLoss)
        #expect(set.polygons.count == 1)

        let circle = PolygonSet.circle(center: .mm(5, 5), radius: .mm(2), tolerance: tolerance)
        #expect(abs(circle.area - Double.pi * 4) < 2 * Double.pi * 2 * tolerance.millimeters)
        #expect(circle.contains(.mm(5, 5)))
        #expect(!circle.contains(.mm(3.5, 3.5)))
    }

    @Test func clockwiseContourGivesSameSet() {
        let contour = Contour.rectangle(Rect(origin: .zero, width: .mm(10), height: .mm(10)))
        let reversed = Contour(start: .zero, segments: [
            .line(to: .mm(0, 10)), .line(to: .mm(10, 10)), .line(to: .mm(10, 0)), .line(to: .zero),
        ])
        #expect(abs(PolygonSet(contour).area - 100) < 1e-9)
        #expect(abs(PolygonSet(reversed).area - 100) < 1e-9)
        expectNormalized(PolygonSet(reversed))
    }

    // MARK: Scale and concurrency

    @Test func unionOfTwoThousandCircles() {
        // Circles of radius 0.6 mm on a 1 mm grid overlap their neighbours but
        // leave a small hole between every four.
        let circles = (0..<2000).map { index in
            PolygonSet.circle(center: .mm(Double(index % 50), Double(index / 50)), radius: .mm(0.6))
        }
        let clock = ContinuousClock()
        var union = PolygonSet()
        let elapsed = clock.measure { union = PolygonSet.union(circles) }
        #expect(union.polygons.count == 1)
        #expect(union.polygons[0].holes.count == 49 * 39)
        #expect(union.area < circles.reduce(0) { $0 + $1.area })
        #expect(union.contains(.mm(0.5, 0)))
        #expect(!union.contains(.mm(0.5, 0.5)))
        #expect(elapsed < .seconds(2), "took \(elapsed)")
        print("union of 2000 circles (\(circles.reduce(0) { $0 + $1.rings[0].count }) points): \(elapsed)")

        let distanceTime = clock.measure {
            #expect(union.distance(to: square(52, 0, 53, 1)) == .mm(52 - 49.6))
        }
        print("distance from that union to a square: \(distanceTime)")
    }

    @Test func concurrentOperations() async {
        let expected = square(0, 0, 10, 10).offset(by: .mm(1)).subtracting(square(3, 3, 7, 7))
        let results = await withTaskGroup(of: PolygonSet.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    square(0, 0, 10, 10).offset(by: .mm(1)).subtracting(square(3, 3, 7, 7))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.count == 16)
        #expect(results.allSatisfy { $0 == expected })
    }

    // MARK: Helpers

    private func expectNormalized(_ set: PolygonSet, sourceLocation: SourceLocation = #_sourceLocation) {
        for polygon in set.polygons {
            #expect(signedArea(polygon.outer) > 0, "outer ring should be counter-clockwise", sourceLocation: sourceLocation)
            for hole in polygon.holes {
                #expect(signedArea(hole) < 0, "hole should be clockwise", sourceLocation: sourceLocation)
                #expect(hole.allSatisfy { Polygon(outer: polygon.outer).contains($0) }, sourceLocation: sourceLocation)
            }
        }
    }
}

private func square(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> PolygonSet {
    .rectangle(Rect(.mm(x0, y0), .mm(x1, y1)))
}

private func signedArea(_ ring: [Point]) -> Double {
    var sum = 0.0
    for (a, b) in zip(ring, ring.dropFirst() + ring.prefix(1)) {
        sum += a.x.millimeters * b.y.millimeters - b.x.millimeters * a.y.millimeters
    }
    return sum / 2
}
