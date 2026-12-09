import Foundation
import Testing
@testable import PCBCore

struct PlacementTests {
    let pad = Point.mm(2, 1)

    @Test func quarterTurnsAreExact() {
        let origin = Point.mm(10, 20)
        #expect(Placement(position: origin, rotation: .degrees(90)).apply(to: pad) == .mm(9, 22))
        #expect(Placement(position: origin, rotation: .degrees(180)).apply(to: pad) == .mm(8, 19))
        #expect(Placement(position: origin, rotation: .degrees(270)).apply(to: pad) == .mm(11, 18))
        #expect(Placement(position: origin, rotation: .degrees(-90)).apply(to: pad) == .mm(11, 18))
    }

    @Test func bottomSideMirrorsBeforeRotating() {
        #expect(Placement(side: .bottom).apply(to: pad) == .mm(-2, 1))
        #expect(Placement(rotation: .degrees(90), side: .bottom).apply(to: pad) == .mm(-1, -2))
    }

    @Test func arbitraryAngleRoundsToNearestNanometer() {
        let rotated = Placement(rotation: .degrees(45)).apply(to: .mm(1, 0))
        let expected = Length.mm(0.5.squareRoot())
        #expect(rotated == Point(x: expected, y: expected))
    }
}

struct ContourTests {
    let rect = Rect(origin: .zero, width: .mm(200), height: .mm(100))

    @Test func rectangle() {
        let contour = Contour.rectangle(rect)
        #expect(contour.isClosed)
        #expect(contour.segments.count == 4)
        #expect(contour.area == 20_000)
        #expect(contour.bounds == rect)
    }

    @Test func roundedRectangleAreaMatchesFormula() {
        let radius = 5.0
        let contour = Contour.rectangle(rect, cornerRadius: .mm(radius))
        #expect(contour.isClosed)
        let expected = 20_000 - (4 - Double.pi) * radius * radius
        #expect(abs(contour.area - expected) < 0.01)
        #expect(contour.bounds == rect)
    }

    @Test func cornerRadiusIsClampedToHalfTheShorterSide() {
        let contour = Contour.rectangle(rect, cornerRadius: .mm(80))
        #expect(contour.isClosed)
        // Fully rounded ends: a 100 × 100 square's worth of circle plus the middle.
        let expected = Double.pi * 50 * 50 + 100 * 100
        #expect(abs(contour.area - expected) < 0.05)
    }

    @Test func circle() {
        let contour = Contour.circle(center: .mm(10, 10), radius: .mm(5))
        #expect(contour.isClosed)
        #expect(abs(contour.area - Double.pi * 25) < 0.01)
        #expect(contour.contains(.mm(10, 10)))
        #expect(!contour.contains(.mm(16, 10)))
    }

    @Test func flatteningStaysWithinTolerance() {
        let center = Point.mm(0, 0)
        let radius = Length.mm(10)
        let tolerance = Length.mm(0.01)
        let points = Contour.circle(center: center, radius: radius).flattened(tolerance: tolerance)
        for (a, b) in zip(points, points.dropFirst()) {
            let midpoint = Point(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            #expect(radius - center.distance(to: midpoint) <= tolerance + .nm(2))
        }
    }

    @Test func containsAndDistance() {
        let contour = Contour.rectangle(rect)
        #expect(contour.contains(.mm(10, 10)))
        #expect(!contour.contains(.mm(-1, 10)))
        #expect(!contour.contains(.mm(201, 50)))
        #expect(contour.distance(from: .mm(10, 10)) == .mm(10))
        #expect(contour.distance(from: .mm(100, 97)) == .mm(3))
        #expect(contour.distance(from: .mm(-4, -3)) == .mm(5))
    }
}
