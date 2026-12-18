import CoreText
import SwiftUI

// The few types that differ between the Mac app and the iPad and iPhone app,
// under one name, so drawing and model code is written once.

#if os(macOS)

typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformImage = NSImage
typealias PlatformView = NSView

extension Color {
    init(platform color: NSColor) { self.init(nsColor: color) }
}

extension PlatformColor {
    /// The accent color the user picked, for selection.
    static var platformAccent: NSColor { .controlAccentColor }
}

extension Image {
    init(platform image: NSImage) { self.init(nsImage: image) }
}

extension NSImage {
    /// A square picture `points` wide from pixels.
    convenience init(cgImage: CGImage, points: CGFloat) {
        self.init(cgImage: cgImage, size: NSSize(width: points, height: points))
    }
}
#else
import AudioToolbox
import UIKit

typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformImage = UIImage
typealias PlatformView = UIView

extension Color {
    init(platform color: UIColor) { self.init(uiColor: color) }
}

extension UIColor {
    /// AppKit's sRGB initializer; UIKit's extended sRGB is the same for
    /// components between 0 and 1.
    convenience init(srgbRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }

    static var platformAccent: UIColor { .tintColor }

    /// AppKit's blend: this color moved `fraction` of the way to `color`.
    func blended(withFraction fraction: CGFloat, of color: UIColor) -> UIColor? {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1), color.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else { return nil }
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * fraction }
        return UIColor(red: mix(r1, r2), green: mix(g1, g2), blue: mix(b1, b2), alpha: mix(a1, a2))
    }
}

extension Image {
    init(platform image: UIImage) { self.init(uiImage: image) }
}

extension UIImage {
    /// A square picture `points` wide from pixels.
    convenience init(cgImage: CGImage, points: CGFloat) {
        self.init(cgImage: cgImage, scale: CGFloat(cgImage.width) / points, orientation: .up)
    }
}
#endif

/// One line of text drawn with Core Text, centered on a point, in a context
/// whose Y axis points up (board coordinates).
enum CanvasText {
    struct Style {
        var size: CGFloat
        var weight: PlatformFont.Weight = .regular
        var monospacedDigits = false
        var color: CGColor
    }

    static func line(_ string: String, _ style: Style) -> CTLine {
        var font = PlatformFont.systemFont(ofSize: style.size, weight: style.weight)
        if style.monospacedDigits {
            font = PlatformFont.monospacedDigitSystemFont(ofSize: style.size, weight: style.weight)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    /// The line's width and height (ascent plus descent).
    static func size(of line: CTLine) -> CGSize {
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return CGSize(width: width, height: ascent + descent)
    }

    static func size(_ string: String, _ style: Style) -> CGSize {
        size(of: line(string, style))
    }

    /// Draws `string` with its box centered on `center`.
    static func draw(_ string: String, _ style: Style, centeredAt center: CGPoint, in context: CGContext) {
        let line = line(string, style)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        draw(line, at: CGPoint(x: center.x - width / 2, y: center.y - (ascent + descent) / 2 + descent), in: context)
    }

    /// Draws `line` with its baseline starting at `baseline`.
    static func draw(_ line: CTLine, at baseline: CGPoint, in context: CGContext) {
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = baseline
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

// MARK: - Small differences in SwiftUI

extension View {
    /// A button that reads as a link: AppKit's link style on the Mac, a
    /// borderless accent-colored button on iPad and iPhone.
    @ViewBuilder func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }

    /// Runs `action` when Escape is pressed (Esc, or ⌘. on the Mac).
    @ViewBuilder func onEscape(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: action)
        #else
        onKeyPress(.escape) {
            action()
            return .handled
        }
        #endif
    }

    /// A point to tick off: a checkbox on the Mac, and on iPad and iPhone a
    /// row to tap with a circle that fills. A switch there would read as a
    /// setting, and takes the width the text needs.
    @ViewBuilder func checkboxToggleStyle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        toggleStyle(ChecklistToggleStyle())
        #endif
    }
}

#if os(iOS)
private struct ChecklistToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .top, spacing: Theme.Spacing.regular) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: Theme.checkColumn)
                configuration.label
                    .multilineTextAlignment(.leading)
                    .padding(.top, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: configuration.isOn)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
#endif

// MARK: - Sounds and links

/// The app's few sounds, from the system's own.
enum PlatformSound {
    /// Something typed can't be used.
    @MainActor static func beep() {
        #if os(macOS)
        NSSound.beep()
        #else
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    /// Listening starts or stops.
    @MainActor static func pop() {
        #if os(macOS)
        NSSound(named: "Pop")?.play()
        #else
        AudioServicesPlaySystemSound(1113)
        #endif
    }

    /// A spoken request was taken and is being worked on.
    @MainActor static func tink() {
        #if os(macOS)
        NSSound(named: "Tink")?.play()
        #else
        AudioServicesPlaySystemSound(1057)
        #endif
    }
}

/// Opens a web page or an email in the app the system uses for it.
@MainActor func openExternally(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
}

enum PlatformAccessibility {
    /// Whether the user asked for less motion.
    @MainActor static var reduceMotion: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }
}

enum PlatformDevice {
    /// What the app runs on, for sentences: "Mac", "iPad" or "iPhone".
    @MainActor static var name: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }
}
