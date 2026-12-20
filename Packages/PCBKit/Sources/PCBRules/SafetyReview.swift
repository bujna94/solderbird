import PCBCore

/// What a person has to confirm before an AI-designed board is made: the
/// hazards found on it (batteries, mains, higher voltages, motors), and the
/// points every AI design needs checked. The design checks catch shorts and
/// broken rules; they can't tell a wrong circuit from a right one.
public enum SafetyReview {
    public struct Hazard: Hashable, Sendable, Identifiable {
        public enum Kind: String, Sendable {
            case lithium, mains, highVoltage, motor, general
        }

        public var kind: Kind
        public var title: String
        /// What on the board made the hazard show up.
        public var found: String
        /// Protection the board seems to lack; worth a closer look.
        public var missing: [String]
        /// What to confirm, one checkbox each.
        public var checks: [Check]

        public var id: Kind { kind }
    }

    /// One point to confirm.
    public struct Check: Hashable, Sendable, ExpressibleByStringLiteral {
        public var text: String
        /// Only a person can confirm it (who has looked at the board, what
        /// they'll plug in, how they'll use it): a review by the assistant
        /// can say what to look at, never that it holds.
        public var personal: Bool

        public init(_ text: String, personal: Bool = false) {
            self.text = text
            self.personal = personal
        }

        public init(stringLiteral value: String) {
            self.init(value)
        }

        static func personal(_ text: String) -> Check { Check(text, personal: true) }
    }

    /// A point as the assistant's review is asked about it, and as its
    /// answer is kept with the board.
    public struct Point: Hashable, Sendable {
        /// Stays the same while the point's wording does: "lithium:A fuse…".
        public var key: String
        /// Short, for the review to answer by: "lithium-2".
        public var ref: String
        public var hazard: String
        public var check: Check
    }

    /// The key a point's answer is kept under.
    public static func key(_ hazard: Hazard, _ check: Check) -> String {
        "\(hazard.kind.rawValue):\(check.text)"
    }

    /// Every point to confirm on `design`, in the order the review shows them.
    public static func points(in design: Design) -> [Point] {
        hazards(in: design).flatMap { hazard in
            hazard.checks.enumerated().map { index, check in
                Point(key: key(hazard, check), ref: "\(hazard.kind.rawValue)-\(index + 1)", hazard: hazard.title, check: check)
            }
        }
    }

    /// The hazards on `design`, most serious first, with the general points
    /// last.
    public static func hazards(in design: Design) -> [Hazard] {
        let board = Evidence(design)
        var hazards: [Hazard] = []

        if let found = board.first(mains) {
            hazards.append(Hazard(
                kind: .mains,
                title: "Mains voltage",
                found: found,
                missing: board.has(fuse) ? [] : ["No fuse found. Mains inputs need one on the live wire."],
                checks: [
                    .personal("A qualified person has reviewed the mains side. Solderbird doesn't check creepage, isolation or slots between mains and low-voltage copper."),
                    "Mains comes in through a certified, enclosed AC-DC module or a fused, isolated design.",
                    .personal("Mains copper is kept well apart from low-voltage parts and from the board's mounting holes."),
                ]
            ))
        }

        if let battery = lithiumHazard(board) {
            hazards.append(battery)
        }

        let volts = board.highestVoltage
        if volts >= 15 || board.has(powerDelivery) {
            let hazardous = volts >= 60
            let found = volts >= 15 ? "Nets at up to \(Self.format(volts)) V" : (board.first(powerDelivery) ?? "")
            hazards.append(Hazard(
                kind: .highVoltage,
                title: hazardous ? "Hazardous voltage" : "Higher supply voltage",
                found: found,
                missing: [],
                checks: (hazardous ? [.personal("Exposed copper and connectors above 60 V can't be touched in use, and a qualified person has reviewed the board.")] : []) + [
                    "Every capacitor, TVS diode and regulator on the high-voltage rail is rated above its highest voltage, with margin. Ceramic capacitors lose much of their capacitance near their rating.",
                    "Parts that only take 5 V or less (USB ESD diodes, small regulators, logic) aren't connected to that rail.",
                ]
            ))
        }

        if let found = board.first(motor) {
            hazards.append(Hazard(
                kind: .motor,
                title: "Motors and coils",
                found: found,
                missing: [],
                checks: [
                    "The driver's current limit suits your motor, and the driver has copper and vias under it to shed heat.",
                    "The supply has bulk capacitance near the driver and survives the voltage a braking motor pushes back. Relay and solenoid coils have flyback diodes.",
                    .personal("Motors are never plugged in or unplugged while the board is powered."),
                ]
            ))
        }

        hazards.append(Hazard(
            kind: .general,
            title: "Every AI design",
            found: "",
            missing: [],
            checks: [
                "Each chip's power, ground and the pins the AI chose match its datasheet.",
                "Part values (resistors, capacitors, inductors) and ratings (voltage, current, power) suit where they're used.",
                "Connectors' pin order matches what plugs into them.",
            ]
        ))
        return hazards
    }

    /// The lithium battery hazard on `design`, if it has one: as `hazards`
    /// finds it, without looking for the others.
    static func lithiumHazard(in design: Design) -> Hazard? {
        lithiumHazard(Evidence(design))
    }

    private static func lithiumHazard(_ board: Evidence) -> Hazard? {
        guard let found = board.first(lithium, unless: coinCell) else { return nil }
        var missing: [String] = []
        if !board.has(cellProtection) {
            missing.append("No cell protection found (a protection IC or a BMS on the pack).")
        }
        if !board.has(fuse) {
            missing.append("No fuse found. A short on the battery side can start a fire.")
        }
        return Hazard(
            kind: .lithium,
            title: "Lithium battery",
            found: found,
            missing: missing,
            checks: [
                "The cells are protected against over-charge, over-discharge and short circuit, on the board or by the pack's own BMS.",
                "A fuse sized for the pack sits close to the battery connector.",
                "The charge voltage and current suit your cells (check the charger's setting resistors).",
                .personal("The battery connector's polarity matches your pack. Ready-made leads are often wired the other way."),
            ]
        )
    }

    // MARK: - What to look for

    /// Words that point at each hazard, in the description, part names and
    /// net names. Matched as whole words, case-insensitively.
    static let mains = ["mains", "230v", "240v", "220v", "120v", "110v", "230 v", "240 v", "120 v", "110 v", "ac-dc", "ac/dc", "acdc", "hlk-pm01", "hlk-5m05", "irm-", "line voltage", "wall outlet", "ac_l", "ac_n", "neutral"]
    static let lithium = ["li-ion", "liion", "lipo", "li-po", "lithium", "18650", "21700", "battery", "batt", "vbat", "vbatt", "bat+", "bat-", "bms", "cell protection", "mcp73831", "tp4056", "bq2407", "bq2410", "bq2507", "bq2560", "bq2589", "bq25798", "bq7692", "bq76920", "dw01", "dw01a", "micro-lipo", "powerboost"]
    static let cellProtection = ["dw01", "dw01a", "bq2970", "bq7692", "bq76920", "bq7693", "bq7694", "s-8254", "s-8261", "ap9101", "bms", "protected", "protection board", "own protection", "pack protection", "protection circuit", "protection pcb"]
    static let fuse = ["fuse", "polyfuse", "ptc", "pptc"]
    /// A coin cell (an RTC backup) isn't a battery pack to protect.
    static let coinCell = ["coin", "cr2032", "cr2025", "cr1220", "cr1225", "lir2032", "rtc"]
    static let powerDelivery = ["usb-pd", "usb pd", "power delivery", "pd trigger", "ch224", "husb238", "ip2721", "stusb4500", "fusb302"]
    static let motor = ["motor", "stepper", "servo", "solenoid", "relay", "tmc2209", "tmc2208", "tmc2226", "tmc5160", "drv8825", "drv8833", "drv8871", "a4988", "l298", "l293", "uln2003"]

    /// Everything on the board the words are matched against.
    struct Evidence {
        /// (what it is, for the user; its text, lowercased)
        var items: [(label: String, text: String)] = []
        var nets: [Net] = []

        init(_ design: Design) {
            let description = design.intent.description.lowercased()
            if !description.isEmpty { items.append(("your description", description)) }
            // The answers the board was built with: the user's own, or the
            // recommended one where they gave none.
            for decision in design.intent.decisions {
                if decision.chosen == Decision.ownAnswer, let own = decision.ownAnswer {
                    items.append(("your answer", own.lowercased()))
                } else if let option = decision.options.first(where: { $0.id == (decision.chosen ?? decision.recommended) }) {
                    items.append(("your answer", option.title.lowercased()))
                }
            }
            for part in design.parts {
                let text = [part.library.footprint, part.library.symbol, part.mpn, part.value, part.reason]
                    .compactMap { $0 }.joined(separator: " ").lowercased()
                items.append((part.reference, text))
            }
            nets = design.nets
            for net in nets { items.append(("net \(net.name)", net.name.lowercased())) }
        }

        /// Where `words` show up, e.g. "Found in U3, net VBAT", leaving out
        /// items that also mention one of `unless`.
        func first(_ words: [String], unless: [String] = []) -> String? {
            let matches = items.filter { item in
                words.contains { SafetyReview.mentions(item.text, word: $0) }
                    && !unless.contains { SafetyReview.mentions(item.text, word: $0) }
            }.map(\.label)
            guard !matches.isEmpty else { return nil }
            let shown = Array(matches.prefix(3))
            let more = matches.count > 3 ? " and \(matches.count - 3) more" : ""
            return "Found in " + shown.joined(separator: ", ") + more
        }

        func has(_ words: [String]) -> Bool { first(words) != nil }

        /// The highest voltage on a net, as set or as its name states.
        var highestVoltage: Double {
            nets.compactMap(\.knownVoltage).max() ?? 0
        }
    }

    /// As `contains(_:word:)`, answering at once when the word's bytes
    /// aren't in the text at all. The words are plain ASCII, and no other
    /// character equals an ASCII one, so a match always has the same bytes.
    static func mentions(_ text: String, word: String) -> Bool {
        let needle = word.utf8
        guard let first = needle.first, needle.allSatisfy({ $0 < 0x80 }) else { return contains(text, word: word) }
        let haystack = text.utf8
        var start = haystack.startIndex
        while let found = haystack[start...].firstIndex(of: first) {
            if haystack[found...].starts(with: needle) { return contains(text, word: word) }
            start = haystack.index(after: found)
        }
        return false
    }

    /// Whether `word` appears in `text` with no letter or digit right
    /// before or after it.
    static func contains(_ text: String, word: String) -> Bool {
        var searchRange = text.startIndex..<text.endIndex
        while let range = text[searchRange].firstRange(of: word) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            let isBoundary: (Character?) -> Bool = { $0.map { !$0.isLetter && !$0.isNumber } ?? true }
            if isBoundary(before) && isBoundary(after) { return true }
            searchRange = range.upperBound..<text.endIndex
        }
        return false
    }

    static func format(_ volts: Double) -> String {
        volts.rounded() == volts ? String(Int(volts)) : String(format: "%.1f", volts)
    }
}
