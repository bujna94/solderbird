// PDF drawing needs Core Graphics, which the browser build doesn't have.
#if canImport(CoreGraphics)
import CoreGraphics
import CoreText
import PCBCore

/// Renders a schematic as a vector PDF, one page per sheet: black on white,
/// KiCad-like line weights, Helvetica text. The drawing itself is
/// `SchematicDrawing`, shared with the web app.
public enum SchematicPDF {
    public static func render(_ schematic: Schematic, design: Design, title: String, date: Date = Date()) -> Data {
        let data = NSMutableData()
        let sheets = schematic.sheets.isEmpty ? [Sheet(title: "")] : schematic.sheets
        guard let consumer = CGDataConsumer(data: data as CFMutableData) else { return Data() }
        var mediaBox = pageRect(sheets[0].size)
        let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Solderbird"]
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, info as CFDictionary) else { return Data() }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let dateText = formatter.string(from: date)
        let parts = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for (index, sheet) in sheets.enumerated() {
            var box = pageRect(sheet.size)
            let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
            context.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
            context.saveGState()
            // Draw in millimeters, Y up like the sheet.
            let scale = 72 / 25.4
            context.scaleBy(x: scale, y: scale)
            draw(sheet, index: index, count: sheets.count, title: title, date: dateText, design: design, parts: parts, in: context)
            context.restoreGState()
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    /// Draws one sheet into `context`, whose units are millimeters with Y up
    /// and the sheet's lower-left corner at the origin. Shared by the PDF and
    /// the on-screen schematic.
    public static func draw(_ sheet: Sheet, index: Int, count: Int, title: String, date: String, design: Design, in context: CGContext) {
        let parts = Dictionary(design.parts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        draw(sheet, index: index, count: count, title: title, date: date, design: design, parts: parts, in: context)
    }

    static func draw(_ sheet: Sheet, index: Int, count: Int, title: String, date: String, design: Design, parts: [ID<Part>: Part], in context: CGContext) {
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        SchematicDrawing.draw(sheet, index: index, count: count, title: title, date: date, design: design, parts: parts, on: CoreGraphicsCanvas(context: context))
    }

    static func pageRect(_ size: Sheet.PaperSize) -> CGRect {
        CGRect(x: 0, y: 0, width: size.width.millimeters * 72 / 25.4, height: size.height.millimeters * 72 / 25.4)
    }
}

/// `SchematicDrawing` on a Core Graphics context working in millimeters.
struct CoreGraphicsCanvas: SchematicCanvas {
    let context: CGContext

    private func cg(_ point: Point) -> CGPoint {
        CGPoint(x: point.x.millimeters, y: point.y.millimeters)
    }

    func polyline(_ points: [Point], width: Double, closed: Bool, fill: SchematicFill, dashed: Bool) {
        guard points.count >= 2 else { return }
        context.saveGState()
        context.beginPath()
        context.addLines(between: points.map(cg))
        if closed { context.closePath() }
        if fill != .none {
            context.setFillColor(CGColor(gray: fill == .paper ? 1 : 0, alpha: 1))
            context.fillPath()
        } else {
            if dashed { context.setLineDash(phase: 0, lengths: [1.5, 1]) }
            context.setLineWidth(width)
            context.strokePath()
        }
        context.restoreGState()
    }

    func circle(center: Point, radius: Double, width: Double, fill: SchematicFill) {
        let rect = CGRect(x: center.x.millimeters - radius, y: center.y.millimeters - radius, width: radius * 2, height: radius * 2)
        context.saveGState()
        if fill != .none {
            context.setFillColor(CGColor(gray: fill == .paper ? 1 : 0, alpha: 1))
            context.fillEllipse(in: rect)
        } else {
            context.setLineWidth(width)
            context.strokeEllipse(in: rect)
        }
        context.restoreGState()
    }

    func drawText(_ string: String, at point: Point, size: Double, alignment: FieldText.Alignment, vertical: SchematicTextVertical, vertical90: Bool, bold: Bool) {
        let anchor = cg(point)
        guard !string.isEmpty else { return }
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size / 0.717, nil)
        let attributes: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true]
        guard let attributed = CFAttributedStringCreate(nil, string as CFString, attributes as CFDictionary) else { return }
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let capHeight = CTFontGetCapHeight(font)
        let descent = CTFontGetDescent(font)
        let dx: CGFloat
        switch alignment {
        case .left: dx = 0
        case .center: dx = -width / 2
        case .right: dx = -width
        }
        let dy: CGFloat
        switch vertical {
        case .baseline: dy = 0
        case .bottom: dy = descent
        case .center: dy = -capHeight / 2
        case .top: dy = -capHeight
        }
        context.saveGState()
        context.translateBy(x: anchor.x, y: anchor.y)
        if vertical90 {
            context.rotate(by: .pi / 2)
        }
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: dx, y: dy)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
#endif
