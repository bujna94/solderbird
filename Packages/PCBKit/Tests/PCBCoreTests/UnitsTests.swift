import Foundation
import Testing
@testable import PCBCore

struct LengthTests {
    @Test func convertsBetweenUnits() {
        #expect(Length.mm(1).nanometers == 1_000_000)
        #expect(Length.mil(1).nanometers == 25_400)
        #expect(Length.inch(1) == .mm(25.4))
        #expect(Length.mm(3.2).millimeters == 3.2)
        #expect(Length.mil(10).mils == 10)
    }

    @Test func repeatedSmallStepsStayExact() {
        var total = Length.zero
        for _ in 0..<1000 {
            total += .mm(0.1)
        }
        #expect(total == .mm(100))
    }

    @Test func arithmetic() {
        #expect(Length.mm(3) + .mm(2) == .mm(5))
        #expect(Length.mm(3) - .mm(5) == .mm(-2))
        #expect(-Length.mm(2) == .mm(-2))
        #expect(Length.mm(3) * 2 == .mm(6))
        #expect(Length.mm(3) * 0.5 == .mm(1.5))
        #expect(Length.mm(3.2) / 2 == .mm(1.6))
        #expect(Length.mm(6) / Length.mm(4) == 1.5)
        #expect(Length.mm(-2).magnitude == .mm(2))
    }

    @Test(arguments: [
        (Length.mm(200), "200 mm"),
        (.mm(3.2), "3.2 mm"),
        (.nm(1), "0.000001 mm"),
        (.mm(-0.5), "-0.5 mm"),
        (.zero, "0 mm"),
    ])
    func description(length: Length, expected: String) {
        #expect(length.description == expected)
    }

    @Test func encodesAsMillimeters() throws {
        let data = try JSONEncoder().encode(Length.mm(3.2))
        #expect(String(decoding: data, as: UTF8.self) == "3.2")
    }

    @Test func codableRoundTripIsExactForAnyNanometerValue() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<10_000 {
            // Up to ±10 m, far beyond any board.
            let original = Length.nm(Int64.random(in: -10_000_000_000...10_000_000_000, using: &generator))
            let decoded = try JSONDecoder().decode(Length.self, from: JSONEncoder().encode(original))
            #expect(decoded == original)
        }
    }

    /// A mistyped or hostile value must not crash: typed values stop at the
    /// largest length, and files with them are refused.
    @Test func outOfRangeValuesDontTrap() {
        #expect(Length.mm(1e20) == .largest)
        #expect(Length.mm(-1e300) == -Length.largest)
        #expect(Length.mm(.infinity) == .largest)
        #expect(Length.mm(.nan) == .zero)
        #expect(Length.largest * 1e9 == .largest)
        for text in ["1e300", "-2e6"] {
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(Length.self, from: Data(text.utf8)) }
        }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Angle.self, from: Data("1e300".utf8)) }
        #expect(Angle.degrees(1e20 + 90).normalized.degrees.isFinite)
        #expect(Angle.degrees(.nan) == .zero)
    }
}

struct AngleTests {
    @Test func normalizes() {
        #expect(Angle.degrees(-90).normalized == .degrees(270))
        #expect(Angle.degrees(450).normalized == .degrees(90))
        #expect(Angle.degrees(360).normalized == .zero)
    }

    @Test func description() {
        #expect(Angle.degrees(90).description == "90°")
        #expect(Angle.degrees(12.5).description == "12.5°")
    }

    @Test func codableRoundTrip() throws {
        let angle = Angle.degrees(33.333)
        let decoded = try JSONDecoder().decode(Angle.self, from: JSONEncoder().encode(angle))
        #expect(decoded == angle)
    }
}
