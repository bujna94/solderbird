import PCBCore
import SwiftUI

/// The app's visual language in one place: board and layer colors, spacing and
/// shapes. Board colors imitate a real green-soldermask, gold-finish board so
/// the 2D and 3D views read as the same physical object.
enum Theme {
    enum Board {
        static let soldermask = PlatformColor(srgbRed: 0.09, green: 0.33, blue: 0.20, alpha: 1)
        /// A solder mask color as it looks on screen.
        static func soldermask(_ mask: SolderMask) -> PlatformColor {
            PlatformColor(srgbRed: mask.red, green: mask.green, blue: mask.blue, alpha: 1)
        }
        static let blackSilkscreen = PlatformColor(srgbRed: 0.08, green: 0.08, blue: 0.08, alpha: 1)
        static let soldermaskBottom = PlatformColor(srgbRed: 0.07, green: 0.24, blue: 0.15, alpha: 1)
        static let edge = PlatformColor(srgbRed: 0.86, green: 0.78, blue: 0.55, alpha: 1)
        /// Bare copper, as in the 3D view and on plated holes.
        static let copper = PlatformColor(srgbRed: 0.88, green: 0.71, blue: 0.36, alpha: 1)
        /// The top and bottom copper in the 2D view: red and blue, as in
        /// KiCad and Eagle, so the side a part is on reads at a glance.
        static let copperTop = PlatformColor(srgbRed: 0.86, green: 0.27, blue: 0.25, alpha: 1)
        static let copperBottom = PlatformColor(srgbRed: 0.30, green: 0.52, blue: 0.93, alpha: 1)
        static let silkscreen = PlatformColor(srgbRed: 0.96, green: 0.96, blue: 0.93, alpha: 1)
        static let silkscreenBottom = PlatformColor(srgbRed: 0.62, green: 0.72, blue: 0.98, alpha: 0.75)
        static let fabrication = PlatformColor(srgbRed: 0.75, green: 0.80, blue: 0.85, alpha: 0.35)
        static let courtyard = PlatformColor(srgbRed: 0.90, green: 0.92, blue: 1.0, alpha: 0.55)
        static let keepout = PlatformColor(srgbRed: 0.95, green: 0.86, blue: 0.55, alpha: 0.55)
        static let grid = PlatformColor(white: 1, alpha: 0.10)
    }

    enum Canvas {
        static let lightBackground = PlatformColor(srgbRed: 0.90, green: 0.91, blue: 0.92, alpha: 1)
        static let background = dynamic(
            dark: PlatformColor(srgbRed: 0.11, green: 0.12, blue: 0.13, alpha: 1),
            light: lightBackground
        )
        static var selection: PlatformColor { .platformAccent }
        static let problem = PlatformColor.systemRed
        static var marqueeFill: PlatformColor { selection.withAlphaComponent(0.12) }
        /// Track pieces a moved part left leading nowhere.
        static let broken = PlatformColor(srgbRed: 1.0, green: 0.30, blue: 0.43, alpha: 1)
        /// Dimension lines read on the green board in both appearances.
        static let dimension = PlatformColor(srgbRed: 0.98, green: 0.84, blue: 0.35, alpha: 1)
        static let dimensionText = PlatformColor(srgbRed: 0.12, green: 0.12, blue: 0.10, alpha: 1)
    }

    enum Spacing {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let regular: CGFloat = 12
        static let large: CGFloat = 20
    }

    /// The width of the mark a checklist row starts with, and of the icon of
    /// the title over it.
    #if os(macOS)
    static let checkColumn: CGFloat = 20
    #else
    static let checkColumn: CGFloat = 28
    #endif

    enum Radius {
        static let control: CGFloat = 8
        static let panel: CGFloat = 14
        /// The library and inspector floating over the board.
        static let card: CGFloat = 20
    }
}

extension Theme.Board {
    /// Each copper layer in its own hue, so they're easy to tell apart when
    /// viewed together: red on the top and blue on the bottom, as in KiCad
    /// and Eagle.
    static func copperLayer(_ layer: CopperLayer, of stackup: Stackup) -> PlatformColor {
        if layer == .top {
            return copperTop
        }
        if layer == .bottom(of: stackup) {
            return copperBottom
        }
        let inner: [PlatformColor] = [
            PlatformColor(srgbRed: 0.93, green: 0.76, blue: 0.25, alpha: 1),
            PlatformColor(srgbRed: 0.72, green: 0.48, blue: 0.86, alpha: 1),
            PlatformColor(srgbRed: 0.35, green: 0.78, blue: 0.78, alpha: 1),
            PlatformColor(srgbRed: 0.95, green: 0.55, blue: 0.25, alpha: 1),
        ]
        return inner[(layer.index - 1) % inner.count]
    }

    static func layerName(_ layer: CopperLayer, of stackup: Stackup) -> String {
        if layer == .top { return "Top" }
        if layer == .bottom(of: stackup) { return "Bottom" }
        return "Inner \(layer.index)"
    }

    static let ratsnest = PlatformColor(white: 1, alpha: 0.55)
    static let via = PlatformColor(srgbRed: 0.85, green: 0.80, blue: 0.62, alpha: 1)
}

extension Theme.Canvas {
    /// A color that follows the system's light or dark appearance.
    static func dynamic(dark: PlatformColor, light: PlatformColor) -> PlatformColor {
        #if os(macOS)
        PlatformColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
        #else
        PlatformColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
        #endif
    }
}
