import PCBCore

/// A problem in how parts are wired together, found from the symbols' pin
/// types: unpowered chips, outputs fighting each other, dangling nets.
public struct ERCViolation: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable, Comparable {
        /// A power input pin isn't connected to anything.
        case unconnectedPowerPin
        /// Two outputs drive the same net.
        case outputConflict
        /// Two power outputs (e.g. two regulators) drive the same net.
        case powerOutputConflict
        /// A net feeds power inputs but nothing on it supplies power.
        case undrivenPowerNet
        /// A pin marked "no connect" is wired to something.
        case noConnectConnected
        /// An input pin of an IC is left floating.
        case floatingInput
        /// A net reaches only one pin.
        case singlePinNet
        /// A net refers to a pad its part doesn't have.
        case unknownPin

        public static func < (lhs: Kind, rhs: Kind) -> Bool {
            allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
        }
    }

    public enum Severity: Int, Hashable, Sendable, Comparable {
        case error, warning
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public var kind: Kind
    public var severity: Severity
    public var message: String
    public var pins: [PinReference]
    public var net: ID<Net>?

    public var parts: [ID<Part>] {
        var seen = Set<ID<Part>>()
        return pins.map(\.part).filter { seen.insert($0).inserted }
    }
}

/// Checks the netlist against the pin types in each part's symbol. Parts
/// without a symbol are only checked for pins that don't exist.
public struct ElectricalRuleChecker: Sendable {
    /// Datasheet knowledge by KiCad symbol: an input its datasheet says may
    /// be left unconnected isn't reported as floating.
    public var knowledge: [String: ComponentKnowledge]

    public init(knowledge: [String: ComponentKnowledge] = [:]) {
        self.knowledge = knowledge
    }

    public func check(_ design: Design) -> [ERCViolation] {
        var violations: [ERCViolation] = []
        let netsByPin = design.netsByPin
        let parts = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func label(_ pin: PinReference) -> String {
            guard let part = parts[pin.part] else { return "?" }
            let name = design.symbol(of: part)?.pinMap()[pin.pad]?.name
            if let name, !name.isEmpty, name != pin.pad, name != "~" {
                return "\(part.reference) pin \(pin.pad) (\(name))"
            }
            return "\(part.reference) pin \(pin.pad)"
        }

        func pinType(_ pin: PinReference) -> SymbolPin.ElectricalType? {
            parts[pin.part].flatMap { design.symbol(of: $0) }?.pinMap()[pin.pad]?.electricalType
        }

        // Pins that don't exist on the part.
        for net in design.nets {
            for pin in net.pins {
                guard let part = parts[pin.part] else {
                    violations.append(ERCViolation(kind: .unknownPin, severity: .error, message: "\(net.name) refers to a part that no longer exists.", pins: [pin], net: net.id))
                    continue
                }
                // A part whose footprint didn't load is reported once, as
                // that; its pins can't be checked.
                guard let footprint = design.footprint(of: part) else { continue }
                if !footprint.pads.contains(where: { $0.number == pin.pad }) {
                    violations.append(ERCViolation(kind: .unknownPin, severity: .error, message: "\(net.name) connects to \(part.reference) pad \(pin.pad), which doesn't exist.", pins: [pin], net: net.id))
                }
            }
        }

        // Pin-by-pin checks on parts with symbols.
        for part in design.parts {
            guard let symbol = design.symbol(of: part) else { continue }
            let isIC = symbol.pins.count > 4
            let mayBeOpen = knowledge[symbol.id]?.openPins ?? []
            var seen = Set<String>()
            for pin in symbol.pins where seen.insert(pin.number).inserted {
                let reference = PinReference(part: part.id, pad: pin.number)
                let connected = netsByPin[reference] != nil
                switch pin.electricalType {
                case .powerIn where !connected && !pin.hidden:
                    violations.append(ERCViolation(kind: .unconnectedPowerPin, severity: .error, message: "\(label(reference)) is a power input but isn't connected.", pins: [reference]))
                case .noConnect where connected:
                    violations.append(ERCViolation(kind: .noConnectConnected, severity: .warning, message: "\(label(reference)) should be left unconnected.", pins: [reference], net: netsByPin[reference]))
                case .input where !connected && isIC && !mayBeOpen.contains(pin.name):
                    violations.append(ERCViolation(kind: .floatingInput, severity: .warning, message: "\(label(reference)) is an input left floating; tie it high or low.", pins: [reference]))
                default:
                    break
                }
            }
        }

        // Net-level checks.
        for net in design.nets {
            let pins = net.pins.filter { parts[$0.part] != nil }
            let hasCopper = design.tracks.contains { $0.net == net.id } || design.vias.contains { $0.net == net.id } || design.zones.contains { $0.net == net.id }
            if pins.count == 1 && !hasCopper {
                violations.append(ERCViolation(kind: .singlePinNet, severity: .warning, message: "\(net.name) connects only \(label(pins[0])).", pins: pins, net: net.id))
            }

            let typed = pins.compactMap { pin in pinType(pin).map { (pin, $0) } }
            let powerOutputs = typed.filter { $0.1 == .powerOut }
            if Set(powerOutputs.map(\.0.part)).count > 1 {
                violations.append(ERCViolation(
                    kind: .powerOutputConflict, severity: .error,
                    message: "\(net.name) is driven by more than one power output: \(powerOutputs.map { label($0.0) }.joined(separator: ", ")).",
                    pins: powerOutputs.map(\.0), net: net.id
                ))
            }
            let outputs = typed.filter { $0.1 == .output }
            if Set(outputs.map(\.0.part)).count > 1 {
                violations.append(ERCViolation(
                    kind: .outputConflict, severity: .error,
                    message: "\(net.name) is driven by more than one output: \(outputs.map { label($0.0) }.joined(separator: ", ")).",
                    pins: outputs.map(\.0), net: net.id
                ))
            }

            // Power inputs need something that supplies them: a power output,
            // or a connector/passive pin bringing power from outside.
            let powerInputs = typed.filter { $0.1 == .powerIn }
            let suppliers = typed.filter { [.powerOut, .passive, .bidirectional, .output, .unspecified].contains($0.1) }
            let untyped = pins.count - typed.count
            if !powerInputs.isEmpty && suppliers.isEmpty && untyped == 0 {
                violations.append(ERCViolation(
                    kind: .undrivenPowerNet, severity: .warning,
                    message: "Nothing supplies power to \(net.name), which feeds \(powerInputs.map { label($0.0) }.joined(separator: ", ")).",
                    pins: powerInputs.map(\.0), net: net.id
                ))
            }
        }

        return violations.sorted { ($0.severity, $0.kind, $0.message) < ($1.severity, $1.kind, $1.message) }
    }
}
