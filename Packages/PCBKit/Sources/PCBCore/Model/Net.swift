/// A pad on a specific part, e.g. pin "3" of U1.
public struct PinReference: Hashable, Sendable, Codable {
    public var part: PCBCore.ID<Part>
    public var pad: String

    public init(part: PCBCore.ID<Part>, pad: String) {
        self.part = part
        self.pad = pad
    }
}

/// What kind of signal a net carries, which drives its routing rules.
public enum NetClass: String, Hashable, Sendable, Codable {
    case signal
    case power
    case ground
    case highCurrent
    case differentialPair
}

/// A set of pads that must be electrically connected.
public struct Net: Identifiable, Hashable, Sendable, Codable {
    public var id: PCBCore.ID<Net>
    public var name: String
    public var netClass: NetClass
    public var pins: [PinReference]
    /// The most continuous current the net carries, in amps, when known.
    /// Tracks are sized for it.
    public var current: Double?
    /// The highest voltage on the net, in volts, when known. Higher voltages
    /// need more space from other nets.
    public var voltage: Double?

    public init(id: PCBCore.ID<Net> = PCBCore.ID(), name: String, netClass: NetClass = .signal, pins: [PinReference] = [], current: Double? = nil, voltage: Double? = nil) {
        self.id = id
        self.name = name
        self.netClass = netClass
        self.pins = pins
        self.current = current
        self.voltage = voltage
    }
}

extension Net {
    /// The net's voltage: as set, or as its name states it ("+24V",
    /// "VBUS_20V", "+3V3").
    public var knownVoltage: Double? {
        voltage ?? Self.stated(inName: name)?.volts
    }

    /// The voltage a net name states: "+24V", "VBUS_20V", "12V0", "3V3" and
    /// "230VAC" give 24, 20, 12, 3.3 and 230.
    public static func voltage(inName name: String) -> Double? {
        stated(inName: name)?.volts
    }

    /// A voltage read from a net name, with what the name says about it.
    struct Stated: Equatable {
        var volts: Double
        /// A rail below ground: "-12V".
        var negative = false
        /// An alternating voltage ("230VAC"), given as RMS.
        var alternating = false
    }

    /// The highest voltage a net name states.
    static func stated(inName name: String) -> Stated? {
        // A voltage has a digit right before its "V": most names have none,
        // and making the expression below takes far longer than this look.
        var previous: UInt8 = 0
        guard name.utf8.contains(where: { byte in
            defer { previous = byte }
            return (byte == UInt8(ascii: "v") || byte == UInt8(ascii: "V")) && (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(previous)
        }) else { return nil }
        let pattern = /(^|[^0-9.])([0-9]+(?:\.[0-9]+)?)[vV]([0-9]+)?((?i:AC|DC))?(?![a-zA-Z])/
        var highest: Stated?
        for match in name.matches(of: pattern) {
            guard var value = Double(match.output.2) else { continue }
            if let decimals = match.output.3, let fraction = Double("0.\(decimals)") { value += fraction }
            guard value > (highest?.volts ?? 0) else { continue }
            // A minus sign makes a negative rail only where it can't be a
            // dash inside the name ("-12V", "V_-5V", not "USB-5V").
            var negative = false
            if let sign = match.output.1.first, sign == "-" || sign == "−" {
                let before = name[..<match.range.lowerBound].last
                negative = before.map { !$0.isLetter && !$0.isNumber } ?? true
            }
            highest = Stated(volts: value, negative: negative, alternating: match.output.4?.uppercased() == "AC")
        }
        return highest
    }

    /// The largest voltage there can be between two nets, for spacing their
    /// copper (IPC-2221 goes by the peak). Nil is copper with no net, at 0 V.
    ///
    /// Two supply rails named for their voltage ("+24V" and "+12V") sit at
    /// steady levels, so they're apart by the difference, or by the sum when
    /// one is below ground ("+12V" and "-12V"). A voltage set on any other
    /// net is the highest it reaches, and nothing says the two reach it
    /// together (mains live and neutral, the phases of a motor), so those are
    /// apart by the larger of the two. Mains is given as RMS; its peak counts.
    public static func voltageBetween(_ a: Net?, _ b: Net?) -> Double {
        VoltageLevel(a).voltage(to: VoltageLevel(b))
    }

    /// What `voltageBetween` needs of one net, read from its name once: for
    /// checks that compare many pairs of nets.
    public struct VoltageLevel: Hashable, Sendable {
        var peak: Double
        var steady: Bool
        var negative: Bool

        /// Copper with no net, at 0 V.
        public static let none = VoltageLevel(peak: 0, steady: true, negative: false)

        private init(peak: Double, steady: Bool, negative: Bool) {
            self.peak = peak
            self.steady = steady
            self.negative = negative
        }

        public init(_ net: Net?) {
            guard let net else {
                self = .none
                return
            }
            let stated = Net.stated(inName: net.name)
            guard let volts = net.voltage ?? stated?.volts, volts > 0 else {
                self = .none
                return
            }
            let alternating = stated?.alternating ?? false
            steady = !alternating && stated != nil && (net.voltage == nil || net.voltage == stated?.volts)
            peak = alternating ? volts * 2.squareRoot() : volts
            negative = stated?.negative ?? false
        }

        /// The largest voltage there can be between the two, as
        /// `voltageBetween`.
        public func voltage(to other: VoltageLevel) -> Double {
            if negative != other.negative { return peak + other.peak }
            if steady && other.steady { return abs(peak - other.peak) }
            return max(peak, other.peak)
        }
    }
}
