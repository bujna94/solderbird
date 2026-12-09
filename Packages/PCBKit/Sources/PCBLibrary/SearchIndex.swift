import PCBCore

/// The library's searchable text, folded to lowercase once when the library
/// loads and kept in one byte buffer, so a search over tens of thousands of
/// parts takes a few milliseconds.
///
/// Per part it keeps the name, MPN, keywords, footprint name and summary, and
/// letters-and-digits-only forms of the name, keywords and footprint, so
/// "sot23" finds "SOT-23" and "usb-c" finds "USB_C".
struct SearchIndex: Sendable {
    static let keywordScore = 40

    private enum Field: Int, CaseIterable {
        case name, compactName, mpn, keywords, compactKeywords, footprint, compactFootprint, summary
    }

    private let bytes: [UInt8]
    /// `Field.allCases.count + 1` offsets into `bytes` per part.
    private let offsets: [Int32]
    let categories: [PartCategory]
    let curatedCount: Int

    init(_ parts: [LibraryPart], curatedCount: Int) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(parts.count * 300)
        var offsets: [Int32] = []
        offsets.reserveCapacity(parts.count * (Field.allCases.count + 1))
        for part in parts {
            let name = Self.fold(part.name)
            let keywords: [UInt8] = part.keywords.flatMap { [UInt8(0x20)] + Self.fold($0) }
            let compactKeywords: [UInt8] = part.keywords.flatMap { [UInt8(0x20)] + Self.compact(Self.fold($0)) }
            let footprintName = part.footprintID.split(separator: ":", maxSplits: 1).last.map(String.init) ?? part.footprintID
            let footprint = Self.fold(footprintName)
            let fields: [[UInt8]] = [
                name, Self.compact(name), Self.fold(part.mpn ?? ""), keywords, compactKeywords, footprint, Self.compact(footprint), Self.fold(part.summary),
            ]
            for field in fields {
                offsets.append(Int32(bytes.count))
                bytes += field
            }
        }
        offsets.append(Int32(bytes.count))
        self.bytes = bytes
        self.offsets = offsets
        categories = parts.map(\.category)
        self.curatedCount = curatedCount
    }

    /// Positions of the parts matching every word of `query` (words that read
    /// as component values may go unmatched), best first, ties in index order.
    func search(_ query: String, category: PartCategory?) -> [Int] {
        let words = query.lowercased().replacingOccurrences(of: "×", with: "x")
            .split(whereSeparator: \.isWhitespace).map { Word(String($0)) }
        guard !words.isEmpty, !bytes.isEmpty else { return [] }
        let whole = Array(words.map(\.text).joined(separator: " ").utf8)
        let stride = Field.allCases.count
        var scored: [(position: Int, score: Int)] = []
        bytes.withUnsafeBufferPointer { buffer in
            let base = buffer.baseAddress!
            for position in categories.indices where category == nil || categories[position] == category {
                let first = position * stride
                func field(_ field: Field) -> UnsafeBufferPointer<UInt8> {
                    let start = Int(offsets[first + field.rawValue]), end = Int(offsets[first + field.rawValue + 1])
                    return UnsafeBufferPointer(start: base + start, count: end - start)
                }
                // Every field of a part lies in one run of bytes; a word found
                // nowhere in it can't score, and most parts are ruled out by
                // this one scan.
                let start = Int(offsets[first]), end = Int(offsets[first + stride])
                let all = UnsafeBufferPointer(start: base + start, count: end - start)
                var total = 0, weakest = Int.max, matched = false
                for word in words {
                    let present = Self.contains(all, word.bytes) || (!word.compact.isEmpty && Self.contains(all, word.compact))
                    let score = present ? Self.score(word, field) : 0
                    if score == 0 && word.isValue { continue }
                    guard score > 0 else { matched = false; break }
                    matched = true
                    total += score
                    weakest = min(weakest, score)
                }
                guard matched else { continue }
                if field(.name).elementsEqual(whole) { total += 50 }
                // Curated parts are checked by hand, so they lead whenever they
                // match on what they are (name, MPN or keywords), not merely
                // on a word in their description or package.
                if position < curatedCount && weakest >= Self.keywordScore { total += 1000 }
                scored.append((position, total))
            }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.position < $1.position }
        return scored.map(\.position)
    }

    private static func score(_ word: Word, _ field: (Field) -> UnsafeBufferPointer<UInt8>) -> Int {
        let compact = !word.compact.isEmpty, long = word.compact.count >= 3
        if hasPrefix(field(.name), word.bytes) { return 100 }
        if compact && hasPrefix(field(.compactName), word.compact) { return 90 }
        if contains(field(.name), word.bytes) { return 60 }
        if compact && contains(field(.compactName), word.compact) { return 55 }
        if contains(field(.mpn), word.bytes) { return 50 }
        if contains(field(.keywords), word.spaced) { return keywordScore }
        if long && contains(field(.compactKeywords), word.spacedCompact) { return keywordScore }
        if contains(field(.footprint), word.bytes) { return 25 }
        if long && contains(field(.compactFootprint), word.compact) { return 20 }
        if contains(field(.summary), word.bytes) { return 10 }
        return 0
    }

    /// A query word in the forms `score` compares.
    struct Word {
        let text: String
        let bytes: [UInt8]
        let compact: [UInt8]
        /// " word", which finds the start of a keyword in " kw1 kw2".
        let spaced: [UInt8]
        let spacedCompact: [UInt8]
        /// A component value such as "10k", "4k7", "100nf", "2.2uh", "3.3v" or "1%".
        let isValue: Bool

        init(_ text: String) {
            self.text = text
            bytes = Array(text.utf8)
            compact = SearchIndex.compact(bytes)
            spaced = [0x20] + bytes
            spacedCompact = [0x20] + compact
            isValue = Self.isValue(text)
        }

        /// Whether `text` is a number and a unit, matching
        /// `[0-9]+([.,][0-9]+)?([pnuµm]?[fh]|[kmr][0-9]*|[mk]?(ω|ohms?)|[mk]?v|[mu]?a|%|w)`.
        /// Written out rather than as a regular expression, which the browser
        /// build doesn't have.
        static func isValue(_ text: String) -> Bool {
            let scalars = Array(text.unicodeScalars)
            func isDigit(_ index: Int) -> Bool { index < scalars.count && ("0"..."9").contains(scalars[index]) }
            var index = 0
            while isDigit(index) { index += 1 }
            guard index > 0 else { return false }
            if index < scalars.count, scalars[index] == "." || scalars[index] == ",", isDigit(index + 1) {
                index += 1
                while isDigit(index) { index += 1 }
            }
            let unit = String(String.UnicodeScalarView(scalars[index...]))
            switch unit {
            case "%", "w", "f", "h", "v", "a", "ω", "ohm", "ohms":
                return true
            default:
                break
            }
            guard let prefix = unit.unicodeScalars.first else { return false }
            let rest = String(unit.dropFirst())
            if "kmr".unicodeScalars.contains(prefix), rest.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }) { return true }
            switch rest {
            case "f", "h": return "pnuµm".unicodeScalars.contains(prefix)
            case "ω", "ohm", "ohms", "v": return prefix == "m" || prefix == "k"
            case "a": return prefix == "m" || prefix == "u"
            default: return false
            }
        }
    }

    /// UTF-8, ASCII letters lowercased, "×" as "x". (Faster than
    /// `lowercased()` over every part, and part text is nearly all ASCII.)
    static func fold(_ text: String) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(text.utf8.count)
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if previous == 0xC3 && byte == 0x97 {
                result[result.count - 1] = 0x78
            } else {
                result.append(byte >= 0x41 && byte <= 0x5A ? byte + 0x20 : byte)
            }
            previous = byte
        }
        return result
    }

    /// Letters and digits only.
    static func compact(_ bytes: [UInt8]) -> [UInt8] {
        bytes.filter { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x7A) || $0 >= 0x80 }
    }

    static func hasPrefix(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count else { return false }
        return needle.withUnsafeBufferPointer { memcmp(haystack.baseAddress!, $0.baseAddress!, needle.count) == 0 }
    }

    static func contains(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard let first = needle.first else { return true }
        let count = needle.count
        guard haystack.count >= count, let base = haystack.baseAddress else { return false }
        return needle.withUnsafeBufferPointer { pin in
            var start = 0
            let last = haystack.count - count
            while start <= last {
                guard let found = memchr(base + start, Int32(first), last - start + 1) else { return false }
                let position = base.distance(to: found.assumingMemoryBound(to: UInt8.self))
                if count == 1 || memcmp(base + position + 1, pin.baseAddress! + 1, count - 1) == 0 { return true }
                start = position + 1
            }
            return false
        }
    }
}
