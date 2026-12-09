import SwiftUI

/// The multimeter's dial setting for a bring-up step, as the plan names it.
enum MeterMode: String, CaseIterable {
    case look, dcVoltage, resistance, diode, continuity, capacitance

    init(_ name: String) {
        self = MeterMode(rawValue: name) ?? .look
    }

    var name: String {
        switch self {
        case .look: "Off"
        case .dcVoltage: "DC volts"
        case .resistance: "Resistance"
        case .diode: "Diode"
        case .continuity: "Continuity (beep)"
        case .capacitance: "Capacitance"
        }
    }

    /// The dial's angle for the setting, degrees clockwise from straight up.
    fileprivate var angle: Double {
        switch self {
        case .look: -120
        case .dcVoltage: -72
        case .resistance: -24
        case .diode: 24
        case .continuity: 72
        case .capacitance: 120
        }
    }
}

/// A digital multimeter, drawn: a pink bumper around a dark face, the LCD
/// reading what the step expects, the dial turned to its setting (it turns
/// when the setting changes), and the red lead in VΩ, the black in COM.
/// Drawn in a 300 × 520 box and scaled to fit.
struct Multimeter: View {
    let mode: MeterMode
    let display: String
    var unit: String?
    var beep: Bool?

    private static let box = CGSize(width: 300, height: 520)
    private static let dial = CGPoint(x: 150, y: 282)

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / Self.box.width, proxy.size.height / Self.box.height)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    drawBody(in: &context)
                }
                Canvas { context, _ in
                    drawKnob(in: &context)
                }
                .rotationEffect(.degrees(mode.angle), anchor: UnitPoint(x: Self.dial.x / Self.box.width, y: Self.dial.y / Self.box.height))
                .animation(.spring(response: 0.65, dampingFraction: 0.55), value: mode)
                Canvas { context, _ in
                    drawLeads(in: &context)
                }
            }
            .frame(width: Self.box.width, height: Self.box.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: Self.box.width * scale, height: Self.box.height * scale, alignment: .topLeading)
        }
        .aspectRatio(Self.box.width / Self.box.height, contentMode: .fit)
        .accessibilityElement()
        .accessibilityLabel(mode == .look ? "Multimeter, switched off" : "Multimeter on \(mode.name), reading \(display.isEmpty ? "nothing" : display)\(unit.map { " \($0)" } ?? "")\(beep == true ? ", beeping" : "")")
    }

    // MARK: - Colors

    private static func hex(_ value: UInt32, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255, opacity: opacity)
    }

    private static let ink = hex(0x1b2419)

    // MARK: - The body

    private func drawBody(in context: inout GraphicsContext) {
        let off = mode == .look
        let bumper = Path(roundedRect: CGRect(x: 6, y: 6, width: 288, height: 452), cornerRadius: 40)
        context.fill(bumper, with: .linearGradient(Gradient(colors: [Self.hex(0xfa4a8e), Self.hex(0xd0145f)]), startPoint: CGPoint(x: 6, y: 6), endPoint: CGPoint(x: 107, y: 458)))
        context.stroke(bumper, with: .color(.white.opacity(0.22)), lineWidth: 1.5)
        context.fill(Path(roundedRect: CGRect(x: 22, y: 22, width: 256, height: 420), cornerRadius: 28), with: .linearGradient(Gradient(colors: [Self.hex(0x2e2333), Self.hex(0x201823)]), startPoint: CGPoint(x: 150, y: 22), endPoint: CGPoint(x: 150, y: 442)))

        // The LCD.
        context.fill(Path(roundedRect: CGRect(x: 38, y: 40, width: 224, height: 118), cornerRadius: 14), with: .color(Self.hex(0x120d15)))
        context.fill(
            Path(roundedRect: CGRect(x: 46, y: 48, width: 208, height: 102), cornerRadius: 8),
            with: .linearGradient(Gradient(colors: off ? [Self.hex(0xa9b2a4), Self.hex(0x9aa496)] : [Self.hex(0xd9e2d2), Self.hex(0xbdc9b6)]), startPoint: CGPoint(x: 46, y: 48), endPoint: CGPoint(x: 88, y: 150))
        )
        if !off { drawReading(in: &context) }

        context.draw(Text("SOLDERBIRD").font(.system(size: 10, weight: .heavy)).kerning(2.4).foregroundColor(Self.hex(0xff7fb1)), at: CGPoint(x: 150, y: 178))

        // The dial: its well, ticks and the settings around it.
        let dial = Self.dial
        let well = Path(ellipseIn: CGRect(x: dial.x - 62, y: dial.y - 62, width: 124, height: 124))
        context.fill(well, with: .color(Self.hex(0x1a141d)))
        context.stroke(well, with: .color(Self.hex(0x3b3040)), lineWidth: 1.5)
        for setting in MeterMode.allCases {
            let active = setting == mode
            var tick = Path()
            tick.move(to: polar(64, setting.angle))
            tick.addLine(to: polar(70, setting.angle))
            context.stroke(tick, with: .color(active ? Self.hex(0xff5c9d) : Self.hex(0x5a4e5f)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            var symbol = context
            let at = polar(84, setting.angle)
            symbol.translateBy(x: at.x, y: at.y)
            drawSymbol(setting, color: active ? Self.hex(0xff5c9d) : Self.hex(0xa397a8), in: &symbol)
        }

        // The jacks.
        for (x, label, ring) in [(88.0, "10A", Self.hex(0x6b6070)), (150, "COM", Self.hex(0x55505a)), (212, "VΩ", Self.hex(0xe0243f))] {
            context.draw(Text(label).font(.system(size: 11, weight: .heavy)).kerning(0.5).foregroundColor(Self.hex(0xc9bfcd)), at: CGPoint(x: x, y: 388))
            context.fill(Path(ellipseIn: CGRect(x: x - 16, y: 404, width: 32, height: 32)), with: .color(Self.hex(0x120d15)))
            context.stroke(Path(ellipseIn: CGRect(x: x - 12.5, y: 407.5, width: 25, height: 25)), with: .color(ring), lineWidth: 3)
            context.fill(Path(ellipseIn: CGRect(x: x - 4.5, y: 415.5, width: 9, height: 9)), with: .color(.black))
        }
    }

    private func polar(_ radius: Double, _ degrees: Double) -> CGPoint {
        let radians = degrees * .pi / 180
        return CGPoint(x: Self.dial.x + radius * sin(radians), y: Self.dial.y - radius * cos(radians))
    }

    /// What the LCD shows: DC and AUTO, the beep and diode marks when they
    /// apply, the digits and the unit.
    private func drawReading(in context: inout GraphicsContext) {
        func lit(_ on: Bool) -> Double { on ? 0.9 : 0.07 }
        let label = Font.system(size: 9.5, weight: .heavy)
        context.draw(Text("DC").font(label).kerning(0.6).foregroundColor(Self.ink.opacity(lit(mode == .dcVoltage))), at: CGPoint(x: 56, y: 62), anchor: .leading)
        context.draw(Text("AUTO").font(label).kerning(0.6).foregroundColor(Self.ink.opacity(lit(true))), at: CGPoint(x: 78, y: 62), anchor: .leading)

        // The beep: a speaker and its waves.
        var beep = context
        beep.translateBy(x: 206, y: 61)
        beep.opacity = lit(mode == .continuity && self.beep == true)
        var speaker = Path()
        speaker.addLines([CGPoint(x: 0, y: -3), CGPoint(x: 3, y: -3), CGPoint(x: 7, y: -6.5), CGPoint(x: 7, y: 6.5), CGPoint(x: 3, y: 3), CGPoint(x: 0, y: 3)])
        speaker.closeSubpath()
        beep.fill(speaker, with: .color(Self.ink))
        var waves = Self.arc(center: CGPoint(x: 8, y: 0.5), radius: 3.5, degrees: 50)
        waves.addPath(Self.arc(center: CGPoint(x: 8.5, y: 0.5), radius: 6.5, degrees: 55))
        beep.stroke(waves, with: .color(Self.ink), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

        // The diode mark.
        var diode = context
        diode.translateBy(x: 236, y: 61)
        diode.opacity = lit(mode == .diode)
        drawDiode(in: &diode, color: Self.ink, size: 0.8)

        // The digits, right-aligned, and the unit.
        drawDigits(display, rightAt: unit == nil ? 240 : 212, top: 76, scale: 0.98, in: &context)
        if let unit {
            context.draw(Text(unit).font(.system(size: unit.count > 1 ? 17 : 20, weight: .heavy)).foregroundColor(Self.ink.opacity(0.9)), at: CGPoint(x: 248, y: 118), anchor: .trailing)
        }
    }

    // MARK: - Seven segments

    private static let digit = (width: 26.0, height: 50.0, thickness: 5.5)

    /// Which segments each character lights: a top, b top right, c bottom
    /// right, d bottom, e bottom left, f top left, g middle.
    private static let glyphs: [Character: String] = [
        "0": "abcdef", "1": "bc", "2": "abged", "3": "abgcd", "4": "fgbc", "5": "afgcd", "6": "afgedc", "7": "abc", "8": "abcdefg", "9": "abcdfg",
        "-": "g", "O": "abcdef", "o": "cdeg", "L": "fed", "E": "afged", "r": "eg", "n": "ceg", "F": "afge", "H": "fbgec", "P": "abfge", "A": "abcefg",
        "u": "cde", "C": "afed", "d": "bcdeg", "b": "cdefg", " ": "",
    ]

    private static let segments: [(Character, Path)] = "abcdefg".map { ($0, segment($0)) }

    /// A segment, pointed at both ends, in a digit's box.
    private static func segment(_ name: Character) -> Path {
        let (w, h, t) = digit
        let half = t / 2, middle = h / 2, gap = 1.2
        func horizontal(_ y: Double) -> [CGPoint] {
            [(half + gap, y), (half + gap + half, y - half), (w - t - gap, y - half), (w - half - gap, y), (w - t - gap, y + half), (half + gap + half, y + half)].map { CGPoint(x: $0.0, y: $0.1) }
        }
        func vertical(_ x: Double, _ y0: Double, _ y1: Double) -> [CGPoint] {
            [(x, y0 + gap), (x + half, y0 + half + gap), (x + half, y1 - half - gap), (x, y1 - gap), (x - half, y1 - half - gap), (x - half, y0 + half + gap)].map { CGPoint(x: $0.0, y: $0.1) }
        }
        let points: [CGPoint] = switch name {
        case "a": horizontal(half)
        case "g": horizontal(middle)
        case "d": horizontal(h - half)
        case "f": vertical(half, half, middle)
        case "b": vertical(w - half, half, middle)
        case "e": vertical(half, middle, h - half)
        default: vertical(w - half, middle, h - half)
        }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return path
    }

    private func drawDigits(_ text: String, rightAt right: Double, top: Double, scale: Double, in context: inout GraphicsContext) {
        // Each character, with a decimal point after it when one follows.
        var cells: [(character: Character, point: Bool)] = []
        for character in text {
            if character == "." || character == "," {
                if cells.isEmpty { cells.append((" ", true)) } else { cells[cells.count - 1].point = true }
            } else {
                cells.append((character, false))
            }
        }
        while cells.count < 4 { cells.insert((" ", false), at: 0) }
        let pitch = Self.digit.width + 9
        var digits = context
        digits.translateBy(x: right - Double(cells.count) * pitch * scale, y: top)
        digits.scaleBy(x: scale, y: scale)
        for (index, cell) in cells.enumerated() {
            let lit = Self.glyphs[cell.character] ?? Self.glyphs[Character(cell.character.uppercased())] ?? ""
            var glyph = digits
            glyph.translateBy(x: Double(index) * pitch, y: 0)
            glyph.concatenate(CGAffineTransform(a: 1, b: 0, c: tan(-7 * .pi / 180), d: 1, tx: 0, ty: 0))
            for (name, path) in Self.segments {
                glyph.fill(path, with: .color(Self.ink.opacity(lit.contains(name) ? 0.92 : 0.06)))
            }
            glyph.fill(Path(ellipseIn: CGRect(x: Self.digit.width + 4.5 - 2.8, y: Self.digit.height - 2.5 - 2.8, width: 5.6, height: 5.6)), with: .color(Self.ink.opacity(cell.point ? 0.92 : 0.06)))
        }
    }

    // MARK: - The dial's symbols

    /// A setting's symbol, centered on the origin, about 16 across.
    private func drawSymbol(_ setting: MeterMode, color: Color, in context: inout GraphicsContext) {
        let stroke = StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
        switch setting {
        case .look:
            context.draw(Text("OFF").font(.system(size: 12.5, weight: .heavy)).kerning(0.5).foregroundColor(color), at: .zero)
        case .dcVoltage:
            context.draw(Text("V").font(.system(size: 16, weight: .heavy)).foregroundColor(color), at: CGPoint(x: -4, y: 0))
            var lines = Path()
            lines.move(to: CGPoint(x: 5, y: -3.5)); lines.addLine(to: CGPoint(x: 14, y: -3.5))
            for x in [5.0, 8.5, 12] {
                lines.move(to: CGPoint(x: x, y: 0.5)); lines.addLine(to: CGPoint(x: x + 2, y: 0.5))
            }
            context.stroke(lines, with: .color(color), style: stroke)
        case .resistance:
            context.draw(Text("Ω").font(.system(size: 17, weight: .heavy)).foregroundColor(color), at: CGPoint(x: 0, y: 0.5))
        case .diode:
            drawDiode(in: &context, color: color, size: 1)
        case .continuity:
            context.fill(Path(ellipseIn: CGRect(x: -7.8, y: -1.8, width: 3.6, height: 3.6)), with: .color(color))
            var waves = Path()
            for (x, radius) in [(-2.0, 4.5), (2, 7.5), (6, 10.5)] {
                waves.addPath(Self.arc(center: CGPoint(x: x - radius * 0.3, y: 0), radius: radius, degrees: 62))
            }
            context.stroke(waves, with: .color(color), style: stroke)
        case .capacitance:
            var plates = Path()
            plates.move(to: CGPoint(x: -9, y: 0)); plates.addLine(to: CGPoint(x: -3, y: 0))
            plates.move(to: CGPoint(x: 3, y: 0)); plates.addLine(to: CGPoint(x: 9, y: 0))
            plates.move(to: CGPoint(x: -3, y: -6.5)); plates.addLine(to: CGPoint(x: -3, y: 6.5))
            plates.move(to: CGPoint(x: 3, y: -6.5)); plates.addQuadCurve(to: CGPoint(x: 3, y: 6.5), control: CGPoint(x: 0.5, y: 0))
            context.stroke(plates, with: .color(color), style: stroke)
        }
    }

    /// An arc opening to the right, `degrees` either side of level, on its own.
    private static func arc(center: CGPoint, radius: Double, degrees: Double) -> Path {
        var path = Path()
        path.addArc(center: center, radius: radius, startAngle: .degrees(-degrees), endAngle: .degrees(degrees), clockwise: false)
        return path
    }

    private func drawDiode(in context: inout GraphicsContext, color: Color, size: Double) {
        var line = Path()
        line.move(to: CGPoint(x: -9 * size, y: 0)); line.addLine(to: CGPoint(x: 9 * size, y: 0))
        line.move(to: CGPoint(x: 4.5 * size, y: -6 * size)); line.addLine(to: CGPoint(x: 4.5 * size, y: 6 * size))
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        var arrow = Path()
        arrow.addLines([CGPoint(x: -4 * size, y: -5.5 * size), CGPoint(x: 4 * size, y: 0), CGPoint(x: -4 * size, y: 5.5 * size)])
        arrow.closeSubpath()
        context.fill(arrow, with: .color(color))
    }

    // MARK: - The knob and the leads

    private func drawKnob(in context: inout GraphicsContext) {
        let dial = Self.dial
        let knob = Path(ellipseIn: CGRect(x: dial.x - 50, y: dial.y - 50, width: 100, height: 100))
        context.fill(knob, with: .radialGradient(Gradient(colors: [Self.hex(0x4a4050), Self.hex(0x17121a)]), center: CGPoint(x: dial.x - 12, y: dial.y - 18), startRadius: 0, endRadius: 80))
        context.stroke(knob, with: .color(.black.opacity(0.5)), lineWidth: 1)
        var ridges = Path()
        for index in 0..<24 {
            ridges.move(to: polar(44, Double(index) * 15))
            ridges.addLine(to: polar(49, Double(index) * 15))
        }
        context.stroke(ridges, with: .color(.black.opacity(0.35)), lineWidth: 1.4)
        let grip = Path(roundedRect: CGRect(x: dial.x - 9, y: dial.y - 46, width: 18, height: 92), cornerRadius: 9)
        context.fill(grip, with: .color(Self.hex(0x2b2330)))
        context.stroke(grip, with: .color(.black.opacity(0.4)), lineWidth: 1)
        context.fill(Path(roundedRect: CGRect(x: dial.x - 3, y: dial.y - 42, width: 6, height: 30), cornerRadius: 3), with: .color(Self.hex(0xff4f93)))
    }

    /// The leads: plugged into COM and VΩ, hanging down over the bumper.
    private func drawLeads(in context: inout GraphicsContext) {
        for (x, color, end, controls) in [
            (150.0, Self.hex(0x262329), CGPoint(x: 122, y: 520), (CGPoint(x: 150, y: 488), CGPoint(x: 130, y: 500))),
            (212, Self.hex(0xe0243f), CGPoint(x: 238, y: 520), (CGPoint(x: 212, y: 488), CGPoint(x: 228, y: 500))),
        ] {
            var cable = Path()
            cable.move(to: CGPoint(x: x, y: 452))
            cable.addCurve(to: end, control1: controls.0, control2: controls.1)
            let fade = Gradient(stops: [.init(color: color, location: 0), .init(color: color, location: 0.7), .init(color: color.opacity(0), location: 1)])
            context.stroke(cable, with: .linearGradient(fade, startPoint: CGPoint(x: x, y: 452), endPoint: CGPoint(x: x, y: 520)), style: StrokeStyle(lineWidth: 8, lineCap: .round))
            var plug = Path()
            plug.move(to: CGPoint(x: x - 9, y: 418))
            plug.addLine(to: CGPoint(x: x + 9, y: 418))
            plug.addLine(to: CGPoint(x: x + 7, y: 452))
            plug.addQuadCurve(to: CGPoint(x: x + 3, y: 456), control: CGPoint(x: x + 7, y: 456))
            plug.addLine(to: CGPoint(x: x - 3, y: 456))
            plug.addQuadCurve(to: CGPoint(x: x - 7, y: 452), control: CGPoint(x: x - 7, y: 456))
            plug.closeSubpath()
            context.fill(plug, with: .color(color))
            context.fill(Path(roundedRect: CGRect(x: x - 9, y: 414, width: 18, height: 9), cornerRadius: 3), with: .color(color))
            var shine = Path()
            shine.move(to: CGPoint(x: x - 4, y: 424))
            shine.addLine(to: CGPoint(x: x - 4, y: 450))
            context.stroke(shine, with: .color(.white.opacity(0.16)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        }
    }
}

/// A multimeter as a line icon, for buttons and menus.
struct MeterIcon: View {
    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height) / 24
            context.translateBy(x: (size.width - 24 * unit) / 2, y: (size.height - 24 * unit) / 2)
            context.scaleBy(x: unit, y: unit)
            var path = Path(roundedRect: CGRect(x: 5, y: 2, width: 14, height: 20), cornerRadius: 3)
            path.addRoundedRect(in: CGRect(x: 8, y: 5, width: 8, height: 4), cornerSize: CGSize(width: 1, height: 1))
            path.addEllipse(in: CGRect(x: 9.5, y: 12, width: 5, height: 5))
            path.move(to: CGPoint(x: 12, y: 14.5)); path.addLine(to: CGPoint(x: 13.4, y: 13))
            path.move(to: CGPoint(x: 9, y: 19.5)); path.addLine(to: CGPoint(x: 9.01, y: 19.5))
            path.move(to: CGPoint(x: 15, y: 19.5)); path.addLine(to: CGPoint(x: 15.01, y: 19.5))
            context.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }
}
