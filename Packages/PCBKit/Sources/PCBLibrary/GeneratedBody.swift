import PCBCore

/// A plain box standing in for a part's 3D model, for the many library parts
/// whose STEP model isn't converted (a mesh for every KiCad package would make
/// the app far larger).
///
/// The box is described entirely by its mesh name, so a design keeps showing
/// it whatever library version opens the file:
///
///     simplePCB_Body:<style>:<width>x<depth>x<height>@<x>,<y>
///
/// in millimeters in the footprint frame (`<x>,<y>` is the body's center), e.g.
/// `simplePCB_Body:ic:4.9x3.9x1.75@0,0`. The style picks the color.
public struct GeneratedBody: Hashable, Sendable {
    public enum Style: String, CaseIterable, Sendable {
        /// Black epoxy: ICs, transistors, diodes, chip resistors.
        case ic
        /// Tan ceramic: chip capacitors.
        case ceramic
        /// Dark grey: inductors, ferrites.
        case inductor
        /// Natural nylon: JST and Molex wire-to-board connectors.
        case natural
        /// Black plastic: pin headers, sockets, IDC and board-to-board connectors.
        case black
        /// Green: screw and spring terminal blocks.
        case green
        /// Blue: relays, trimmers, film capacitors.
        case blue
        /// Milky white: LEDs, optocouplers' and displays' faces.
        case white
        /// Bright metal: USB and card shells, crystal cans, shields.
        case metal
        /// Dark sleeve: electrolytic capacitors.
        case electrolytic
        /// Green circuit board: modules.
        case module
        /// A tactile push button: black base, metal cover and a round plunger.
        case button

        var material: MeshAsset.Material {
            switch self {
            case .ic: MeshAsset.Material(red: 0.09, green: 0.09, blue: 0.1, roughness: 0.6)
            case .ceramic: MeshAsset.Material(red: 0.72, green: 0.62, blue: 0.47, roughness: 0.6)
            case .inductor: MeshAsset.Material(red: 0.22, green: 0.22, blue: 0.23, roughness: 0.55)
            case .natural: MeshAsset.Material(red: 0.93, green: 0.91, blue: 0.85, roughness: 0.5)
            case .black: MeshAsset.Material(red: 0.11, green: 0.11, blue: 0.11, roughness: 0.55)
            case .green: MeshAsset.Material(red: 0.18, green: 0.53, blue: 0.3, roughness: 0.5)
            case .blue: MeshAsset.Material(red: 0.16, green: 0.33, blue: 0.62, roughness: 0.5)
            case .white: MeshAsset.Material(red: 0.94, green: 0.94, blue: 0.92, roughness: 0.3)
            case .metal: MeshAsset.Material(red: 0.78, green: 0.78, blue: 0.79, metallic: 1, roughness: 0.35)
            case .electrolytic: MeshAsset.Material(red: 0.12, green: 0.17, blue: 0.3, roughness: 0.45)
            case .module: MeshAsset.Material(red: 0.12, green: 0.4, blue: 0.24, roughness: 0.5)
            case .button: Style.black.material
            }
        }

        /// Push buttons and tactile switches, by KiCad footprint id
        /// ("Button_Switch_SMD:SW_Push_1P1T_NO_CK_PTS125Sx43SMTR").
        public static func isPushButton(footprintID: String) -> Bool {
            let parts = footprintID.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, parts[0].hasPrefix("Button_Switch") else { return false }
            let name = parts[1].lowercased()
            return ["push", "tactile", "tact_"].contains { name.contains($0) }
        }
    }

    public static let prefix = "simplePCB_Body:"

    public var style: Style
    /// Width (X), depth (Y) and height (Z) in millimeters.
    public var size: SIMD3<Double>
    /// The body's center in the footprint frame, millimeters.
    public var center: SIMD2<Double>

    public init(style: Style, size: SIMD3<Double>, center: SIMD2<Double>) {
        self.style = style
        self.size = size
        self.center = center
    }

    /// Parses a mesh name; nil unless it's a well-formed generated-body name.
    public init?(name: String) {
        guard name.hasPrefix(Self.prefix) else { return nil }
        let fields = name.dropFirst(Self.prefix.count).split(separator: ":")
        guard fields.count == 2, let style = Style(rawValue: String(fields[0])) else { return nil }
        let geometry = fields[1].split(separator: "@")
        guard geometry.count == 2 else { return nil }
        let dimensions = geometry[0].split(separator: "x").compactMap { Double($0) }
        let center = geometry[1].split(separator: ",").compactMap { Double($0) }
        guard dimensions.count == 3, center.count == 2,
              dimensions.allSatisfy({ $0 > 0 && $0 < 1000 }), center.allSatisfy({ abs($0) < 1000 }) else { return nil }
        self.style = style
        size = SIMD3(dimensions[0], dimensions[1], dimensions[2])
        self.center = SIMD2(center[0], center[1])
    }

    public var name: String {
        func format(_ value: Double) -> String {
            var text = String(format: "%.2f", value)
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            return text == "-0" ? "0" : text
        }
        return "\(Self.prefix)\(style.rawValue):\(format(size.x))x\(format(size.y))x\(format(size.z))@\(format(center.x)),\(format(center.y))"
    }

    /// Push buttons in packs built before the button style came as plain
    /// black boxes; this gives them the button style.
    public static func upgrade(_ footprint: inout Footprint) {
        guard let model = footprint.model, var body = GeneratedBody(name: model.name), body.style == .black,
              Style.isPushButton(footprintID: footprint.id)
        else { return }
        body.style = .button
        footprint.model?.name = body.name
    }

    /// The body standing on the board (z = 0): a box, or for a button a base,
    /// a metal cover and a round plunger.
    public func mesh() -> MeshAsset {
        if style == .module {
            return moduleMesh()
        }
        guard style == .button else {
            return MeshAsset(submeshes: [Self.box(name: "body", material: style.material, size: SIMD3(size), bottom: 0, center: center)])
        }
        // A tactile switch is mostly plunger above a low base: a 12 mm one
        // 4.3 mm tall has a 3.5 mm base and a 7 mm plunger.
        let base = min(size.z, max(1, min(size.z * 0.55, min(size.x, size.y) * 0.3)))
        let cover = min(0.25, size.z - base)
        let plunger = max(0, size.z - base - cover)
        var submeshes = [Self.box(name: "body", material: Style.black.material, size: SIMD3(size.x, size.y, base), bottom: 0, center: center)]
        if cover > 0 {
            submeshes.append(Self.box(
                name: "cover", material: Style.metal.material,
                size: SIMD3(size.x * 0.96, size.y * 0.96, cover), bottom: base, center: center
            ))
        }
        if plunger > 0 {
            submeshes.append(Self.cylinder(
                name: "plunger", material: MeshAsset.Material(red: 0.15, green: 0.15, blue: 0.16, roughness: 0.45),
                radius: min(size.x, size.y) * 0.29, bottom: base + cover, height: plunger, center: center
            ))
        }
        return MeshAsset(submeshes: submeshes)
    }

    /// A module as it looks: a thin green board with a metal shield over
    /// most of it, rather than a solid green block.
    private func moduleMesh() -> MeshAsset {
        let board = min(1.0, size.z * 0.4)
        let inset = min(0.6, min(size.x, size.y) * 0.08)
        let shield = min(max(0, size.z - board), 3.2)
        var submeshes = [Self.box(name: "board", material: Style.module.material, size: SIMD3(size.x, size.y, board), bottom: 0, center: center)]
        if shield > 0 {
            submeshes.append(Self.box(
                name: "shield", material: Style.metal.material,
                size: SIMD3(size.x - 2 * inset, size.y - 2 * inset, shield), bottom: board, center: center
            ))
        }
        return MeshAsset(submeshes: submeshes)
    }

    /// A box with one flat normal per face.
    private static func box(name: String, material: MeshAsset.Material, size: SIMD3<Double>, bottom: Double, center: SIMD2<Double>) -> MeshAsset.Submesh {
        var submesh = MeshAsset.Submesh(name: name, material: material, positions: [], normals: [], indices: [])
        let half = SIMD3<Float>(Float(size.x / 2), Float(size.y / 2), Float(size.z / 2))
        let middle = SIMD3<Float>(Float(center.x), Float(center.y), Float(bottom + size.z / 2))
        // Each face: outward normal and two in-plane axes (u × v = normal), so
        // the corners c±u±v come out counter-clockwise seen from outside.
        let faces: [(normal: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(1, 0, 0)),
            (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(1, 0, 0)),
        ]
        for face in faces {
            let base = UInt32(submesh.positions.count)
            let c = middle + face.normal * half
            let u = face.u * half
            let v = face.v * half
            submesh.positions += [c - u - v, c + u - v, c + u + v, c - u + v]
            submesh.normals += Array(repeating: face.normal, count: 4)
            submesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
        }
        return submesh
    }

    /// An upright cylinder with a flat top, smooth sides.
    private static func cylinder(name: String, material: MeshAsset.Material, radius: Double, bottom: Double, height: Double, center: SIMD2<Double>, segments: Int = 32) -> MeshAsset.Submesh {
        var submesh = MeshAsset.Submesh(name: name, material: material, positions: [], normals: [], indices: [])
        let (r, z0, z1) = (Float(radius), Float(bottom), Float(bottom + height))
        let c = SIMD2<Float>(Float(center.x), Float(center.y))
        for i in 0...segments {
            let angle = Float(i) / Float(segments) * 2 * .pi
            let n = SIMD3<Float>(cos(angle), sin(angle), 0)
            submesh.positions += [SIMD3(c.x + r * n.x, c.y + r * n.y, z0), SIMD3(c.x + r * n.x, c.y + r * n.y, z1)]
            submesh.normals += [n, n]
        }
        for i in 0..<UInt32(segments) {
            let a = i * 2
            // Counter-clockwise seen from outside.
            submesh.indices += [a, a + 2, a + 3, a, a + 3, a + 1]
        }
        let top = UInt32(submesh.positions.count)
        submesh.positions.append(SIMD3(c.x, c.y, z1))
        submesh.normals.append(SIMD3(0, 0, 1))
        for i in 0...segments {
            let angle = Float(i) / Float(segments) * 2 * .pi
            submesh.positions.append(SIMD3(c.x + r * cos(angle), c.y + r * sin(angle), z1))
            submesh.normals.append(SIMD3(0, 0, 1))
        }
        for i in 0..<UInt32(segments) {
            submesh.indices += [top, top + 1 + i, top + 2 + i]
        }
        return submesh
    }
}
