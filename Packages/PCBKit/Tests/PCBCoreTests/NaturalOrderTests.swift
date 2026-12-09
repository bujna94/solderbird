import Foundation
import Testing
import PCBCore

/// `naturalComparison` is written out by hand (the browser build has no
/// Foundation string comparison); this checks it against Foundation's.
@Suite struct NaturalOrderTests {
    @Test func matchesFoundation() {
        var generator = SystemRandomNumberGenerator()
        let pieces = ["R", "r", "C", "U", "J", "SW", "LED", "1", "2", "9", "10", "01", "007", "100", "_", "-", "A", "b", "B", "+", "GND", "VCC", "", "3V3"]
        var words = ["R1", "R2", "R10", "r10", "R01", "R1A", "R1a", "U1", "U10A", "A1", "A10", "B2", "1", "01", "001", "10", "", "GND", "gnd", "EP", "MP", "S1", "SH"]
        for _ in 0..<4000 {
            words.append((0..<Int.random(in: 1...4, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }.joined())
        }
        for a in words.prefix(400) {
            for b in words.shuffled(using: &generator).prefix(40) {
                #expect(naturalComparison(a, b) == a.compare(b, options: [.numeric, .caseInsensitive]), "\(a) vs \(b)")
            }
        }
    }

    @Test func countsLikePeople() {
        #expect(["R10", "R2", "R1", "C3", "c1"].sorted(by: naturalOrder) == ["c1", "C3", "R1", "R2", "R10"])
    }
}
