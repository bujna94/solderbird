import PCBCore

/// One Gerber image of the board.
enum GerberLayer: Hashable {
    /// Copper layer by index: 0 is the top.
    case copper(Int)
    case solderMask(BoardSide)
    case paste(BoardSide)
    case silkscreen(BoardSide)
    /// The board's edges and cutouts.
    case outline

    static func all(layerCount: Int) -> [GerberLayer] {
        (0..<layerCount).map(GerberLayer.copper)
            + [.solderMask(.top), .solderMask(.bottom), .paste(.top), .paste(.bottom)]
            + [.silkscreen(.top), .silkscreen(.bottom), .outline]
    }

    /// KiCad's layer names, which fabs and viewers recognize on sight.
    func fileSuffix(layerCount: Int) -> String {
        switch self {
        case .copper(let index):
            index == 0 ? "F_Cu" : index == layerCount - 1 ? "B_Cu" : "In\(index)_Cu"
        case .solderMask(let side): "\(side.prefix)_Mask"
        case .paste(let side): "\(side.prefix)_Paste"
        case .silkscreen(let side): "\(side.prefix)_Silkscreen"
        case .outline: "Edge_Cuts"
        }
    }

    func fileFunction(layerCount: Int) -> String {
        switch self {
        case .copper(let index):
            "Copper,L\(index + 1),\(index == 0 ? "Top" : index == layerCount - 1 ? "Bot" : "Inr")"
        case .solderMask(let side): "Soldermask,\(side.x2Name)"
        case .paste(let side): "Paste,\(side.x2Name)"
        case .silkscreen(let side): "Legend,\(side.x2Name)"
        case .outline: "Profile,NP"
        }
    }

    /// The spec marks the solder mask image negative: it draws where mask is
    /// removed, not where it is.
    var polarity: String {
        if case .solderMask = self { "Negative" } else { "Positive" }
    }
}

extension BoardSide {
    fileprivate var prefix: String { self == .top ? "F" : "B" }
    fileprivate var x2Name: String { self == .top ? "Top" : "Bot" }
}

enum GerberExport {
    /// Width of the line tracing the board edge. Fabs route along its center,
    /// so the width only affects how the file looks.
    static let profileWidth = Length.mm(0.1)
    /// Used for silkscreen strokes that a footprint gives no width, which
    /// would otherwise print nothing.
    static let fallbackSilkscreenWidth = Length.mm(0.1)

    static func render(_ layer: GerberLayer, model: ExportModel, options: ExportOptions) throws -> String {
        var writer = GerberWriter(
            fileFunction: layer.fileFunction(layerCount: model.layerCount),
            polarity: layer.polarity,
            options: options
        )
        switch layer {
        case .copper(let index):
            drawCopper(layer: index, model: model, options: options, into: &writer)
        case .solderMask(let side):
            drawSolderMask(side: side, model: model, options: options, into: &writer)
        case .paste(let side):
            for placed in model.pads where placed.pad.paste && placed.smdSide == side {
                if let aperture = padAperture(placed, expansion: options.pasteExpansion) {
                    writer.flash(aperture, at: placed.center)
                }
            }
        case .silkscreen(let side):
            drawSilkscreen(side: side, model: model, options: options, into: &writer)
        case .outline:
            let board = model.design.board
            for contour in [board.outline.contour] + board.cutouts {
                writer.stroke(contour, width: profileWidth, function: "Profile")
            }
        }
        return try writer.render()
    }

    private static func drawCopper(layer index: Int, model: ExportModel, options: ExportOptions, into writer: inout GerberWriter) {
        drawPours(layer: index, model: model, into: &writer)

        for placed in model.pads where placed.hasCopper(onLayer: index, layerCount: model.layerCount) {
            guard let aperture = padAperture(placed) else { continue }
            let reference = placed.part.reference
            var attributes = [objectAttribute(".P", reference, placed.pad.number)]
            if let net = placed.net {
                attributes.append(objectAttribute(".N", net))
            }
            attributes.append(objectAttribute(".C", reference))
            let function = placed.pad.kind == .smd ? "SMDPad,CuDef" : "ComponentPad"
            writer.flash(aperture, function: function, at: placed.center, attributes: attributes)
        }

        // Only through vias pass the model check, so every via is on every layer.
        for via in model.design.vias {
            writer.flash(.circle(diameter: via.diameter), function: "ViaPad", at: via.position, attributes: netAttributes(via.net, model))
        }

        for hole in model.design.board.holes where hole.plated {
            let ring = ApertureShape.circle(diameter: hole.diameter + options.mountingHoleRing * 2)
            writer.flash(ring, function: "WasherPad", at: hole.position)
        }

        for track in model.design.tracks where track.layer.index == index {
            writer.stroke(polyline: [track.start, track.end], width: track.width, function: "Conductor", attributes: netAttributes(track.net, model))
        }
    }

    /// Copper pour fills as regions. Gerber regions can't have holes, so each
    /// hole is drawn in clear polarity right after its polygon. Drawing the
    /// polygons with the larger outer ring first means a clear hole only ever
    /// covers polygons drawn later (the copper inside it), never earlier
    /// copper. The order goes by the outer ring, not the copper's own area: a
    /// thin frame around another net's pour has little copper but must still
    /// come before the pour in its middle.
    private static func drawPours(layer index: Int, model: ExportModel, into writer: inout GerberWriter) {
        var polygons: [(polygon: Polygon, net: ID<Net>?)] = []
        for zone in model.design.zones where zone.layer.index == index {
            for polygon in model.fills[zone.id]?.polygons ?? [] {
                polygons.append((polygon, zone.net))
            }
        }
        polygons.sort { $0.polygon.outerArea > $1.polygon.outerArea }

        func contour(_ ring: [Point]) -> Contour {
            Contour(start: ring[0], segments: ring.dropFirst().map { .line(to: $0) } + [.line(to: ring[0])])
        }

        for (polygon, net) in polygons where polygon.outer.count > 2 {
            writer.fill(contour(polygon.outer), attributes: netAttributes(net, model))
            let holes = polygon.holes.filter { $0.count > 2 }
            guard !holes.isEmpty else { continue }
            writer.setPolarity(clear: true)
            for hole in holes {
                writer.fill(contour(hole))
            }
            writer.setPolarity(clear: false)
        }
    }

    private static func drawSolderMask(side: BoardSide, model: ExportModel, options: ExportOptions, into writer: inout GerberWriter) {
        let expansion = options.solderMaskExpansion
        for placed in model.pads where placed.isExposed(on: side) {
            if let aperture = padAperture(placed, expansion: expansion) {
                writer.flash(aperture, at: placed.center)
            }
        }
        if !options.tentVias {
            for via in model.design.vias {
                writer.flash(.circle(diameter: via.diameter + expansion * 2), at: via.position)
            }
        }
        for hole in model.design.board.holes {
            let copper = hole.plated ? hole.diameter + options.mountingHoleRing * 2 : hole.diameter
            writer.flash(.circle(diameter: copper + expansion * 2), at: hole.position)
        }
    }

    private static func drawSilkscreen(side: BoardSide, model: ExportModel, options: ExportOptions, into writer: inout GerberWriter) {
        for part in model.design.parts {
            guard let footprint = model.footprint(of: part) else { continue }
            let placement = part.placement
            for graphic in footprint.graphics where graphic.layer == .silkscreen {
                let graphicSide: BoardSide = graphic.side == placement.side ? .top : .bottom
                if graphicSide == side {
                    draw(graphic, placement: placement, into: &writer)
                }
            }

            guard options.referenceText.isEnabled, placement.side == side,
                  let courtyard = model.design.courtyard(of: part) else { continue }
            let style = options.referenceText
            let pads = model.pads
                .filter { $0.part.id == part.id && $0.isExposed(on: side) }
                .map { $0.pad.contour.transformed(by: placement).bounds }
            if let label = ReferenceLabel.placement(
                text: part.reference,
                courtyard: courtyard.bounds,
                pads: pads,
                board: model.design.board.bounds,
                side: side,
                style: style
            ) {
                for line in ReferenceLabel.strokes(text: part.reference, at: label, style: style) {
                    writer.stroke(polyline: line, width: style.strokeWidth)
                }
            }
        }

        // Board text, mirrored on the bottom so it reads from below.
        for text in model.design.texts where text.side == side {
            for line in text.strokes where !line.isEmpty {
                writer.stroke(polyline: line, width: text.strokeWidth)
            }
        }
    }

    private static func draw(_ graphic: FootprintGraphic, placement: Placement, into writer: inout GerberWriter) {
        let width = graphic.strokeWidth > .zero ? graphic.strokeWidth : fallbackSilkscreenWidth
        let mirrored = placement.side == .bottom
        let map = placement.apply
        switch graphic.shape {
        case .line(let from, let to):
            writer.stroke(polyline: [map(from), map(to)], width: width)
        case .arc(let center, let from, let to, let clockwise):
            // Mirroring reverses the direction an arc turns.
            writer.stroke(from: map(from), [.arc(center: map(center), to: map(to), clockwise: clockwise != mirrored)], width: width)
        case .circle(let center, let radius):
            if graphic.filled {
                writer.flash(.circle(diameter: radius * 2 + graphic.strokeWidth), at: map(center))
            } else {
                writer.stroke(Contour.circle(center: center, radius: radius).transformed(by: placement), width: width)
            }
        case .polygon(let points):
            let mapped = points.map(map)
            guard let first = mapped.first else { return }
            if graphic.filled, mapped.count >= 3 {
                writer.fill(Contour(start: first, segments: (mapped.dropFirst() + [first]).map { .line(to: $0) }))
                guard graphic.strokeWidth > .zero else { return }
            }
            writer.stroke(polyline: mapped + [first], width: width)
        }
    }

    private static func netAttributes(_ net: ID<Net>?, _ model: ExportModel) -> [String] {
        guard let net, let name = model.netNames[net] else { return [] }
        return [objectAttribute(".N", name)]
    }
}
