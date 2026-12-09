import Foundation
import Testing
@testable import PCBLibrary

/// The search's value matcher is written out by hand (the browser build has no
/// regular expressions); this checks it against the pattern it replaces.
@Suite struct SearchValueTests {
    let pattern = try! NSRegularExpression(
        pattern: #"^[0-9]+([.,][0-9]+)?([pnuµm]?[fh]|[kmr][0-9]*|[mk]?(ω|ohms?)|[mk]?v|[mu]?a|%|w)$"#
    )

    @Test func matchesThePattern() {
        let numbers = ["0", "1", "10", "4", "2.2", "3,3", "100", "1.", "1.5.2", ""]
        let units = ["", "f", "h", "pf", "nf", "uf", "µf", "mf", "uh", "mh", "k", "m", "r", "k7", "r47", "m3",
                     "ω", "kω", "mω", "ohm", "ohms", "kohm", "mohms", "v", "mv", "kv", "uv", "a", "ma", "ua", "ka",
                     "%", "w", "kw", "x", "nh", "pnf", "ohmz", ".5k", "k.", "μf"]
        for number in numbers {
            for unit in units {
                let text = number + unit
                let expected = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                #expect(SearchIndex.Word.isValue(text) == expected, "\(text)")
            }
        }
    }
}
