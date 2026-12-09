import SwiftUI

// Pointer and keyboard input the board views share, made from AppKit events
// on the Mac and from touches, the iPad pointer and hardware keyboards on
// iPad and iPhone.

/// The modifier keys held during a press, drag or key.
struct PointerModifiers: OptionSet {
    let rawValue: Int
    static let shift = PointerModifiers(rawValue: 1 << 0)
    static let option = PointerModifiers(rawValue: 1 << 1)
    static let command = PointerModifiers(rawValue: 1 << 2)
    static let control = PointerModifiers(rawValue: 1 << 3)
}

/// A key pressed over a board view.
struct KeyInput {
    enum Special {
        case delete, enter, leftArrow, rightArrow, upArrow, downArrow
    }

    /// The characters without modifiers; Escape is "\u{1b}".
    var characters: String
    var special: Special?
    var modifiers: PointerModifiers
}

/// The corner a resize cursor points from, as seen on screen.
enum ResizeCorner {
    case topLeft, topRight, bottomLeft, bottomRight
}

/// The pointer's look over a board view. iPad and iPhone keep the system's.
enum CursorShape {
    case arrow, openHand, closedHand, crosshair, iBeam, pointingHand
    case resize(ResizeCorner)

    @MainActor func set() {
        #if os(macOS)
        switch self {
        case .arrow: NSCursor.arrow.set()
        case .openHand: NSCursor.openHand.set()
        case .closedHand: NSCursor.closedHand.set()
        case .crosshair: NSCursor.crosshair.set()
        case .iBeam: NSCursor.iBeam.set()
        case .pointingHand: NSCursor.pointingHand.set()
        case .resize(let corner):
            let position: NSCursor.FrameResizePosition = switch corner {
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            NSCursor.frameResize(position: position, directions: .all).set()
        }
        #endif
    }
}

#if os(macOS)
typealias PlatformMenu = NSMenu

extension PointerModifiers {
    init(_ flags: NSEvent.ModifierFlags) {
        var modifiers: PointerModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        self = modifiers
    }
}

extension KeyInput {
    init(_ event: NSEvent) {
        let special: Special? = switch event.specialKey {
        case .delete?, .backspace?, .deleteForward?: .delete
        case .carriageReturn?, .enter?: .enter
        case .leftArrow?: .leftArrow
        case .rightArrow?: .rightArrow
        case .upArrow?: .upArrow
        case .downArrow?: .downArrow
        default: nil
        }
        self.init(characters: event.charactersIgnoringModifiers ?? "", special: special, modifiers: PointerModifiers(event.modifierFlags))
    }
}
#else
typealias PlatformMenu = UIMenu

extension PointerModifiers {
    init(_ flags: UIKeyModifierFlags) {
        var modifiers: PointerModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.control) { modifiers.insert(.control) }
        self = modifiers
    }
}

extension KeyInput {
    init(_ key: UIKey) {
        var characters = key.charactersIgnoringModifiers
        let special: Special?
        switch key.keyCode {
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward: special = .delete
        case .keyboardReturnOrEnter, .keypadEnter: special = .enter
        case .keyboardLeftArrow: special = .leftArrow
        case .keyboardRightArrow: special = .rightArrow
        case .keyboardUpArrow: special = .upArrow
        case .keyboardDownArrow: special = .downArrow
        case .keyboardEscape:
            special = nil
            characters = "\u{1b}"
        default: special = nil
        }
        self.init(characters: characters, special: special, modifiers: PointerModifiers(key.modifierFlags))
    }
}
#endif

/// What the hover card says about a part.
struct HoverBubbleContent: Equatable {
    /// Reference and value or part number, e.g. "C3 · 100 nF".
    var title: String
    /// What it is and does.
    var detail: String?
    /// The pad under the pointer: its pin and net.
    var pin: String?
    /// Why it's on the board.
    var reason: String?
    /// Its package.
    var package: String?
}

extension HoverBubbleContent {
    init(_ description: PartDescription, pin: String? = nil) {
        self.init(title: description.title, detail: description.what, pin: pin, reason: description.why, package: description.package)
    }
}

/// What a board view does with presses, drags, hovering, zooming, keys and
/// its context menu, from the mouse or from touches.
struct PointerEvents {
    /// Location (top-left origin), modifiers, click count.
    var down: (CGPoint, PointerModifiers, Int) -> Void
    /// Location, translation since the press, modifiers.
    var drag: (CGPoint, CGSize, PointerModifiers) -> Void
    var up: (CGPoint, CGSize, PointerModifiers) -> Void
    /// The pointer's location, or nil when it leaves.
    var hover: (CGPoint?) -> Void
    /// The press was taken over (by a second finger or the menu) and
    /// nothing it started should happen. Never on the Mac.
    var cancel: () -> Void = {}
    /// Multiplies the camera distance.
    var zoom: (Float) -> Void
    /// A key pressed while the view has focus; true when handled.
    var key: (KeyInput) -> Bool = { _ in false }
    /// Edit › Select All (⌘A) while the view has focus.
    var selectAll: () -> Void = {}
    /// The context menu at a location, if any.
    var menu: (CGPoint) -> PlatformMenu? = { _ in nil }
    /// What to say about the part at a location, shown once the
    /// pointer rests there.
    var describe: (CGPoint) -> HoverBubbleContent? = { _ in nil }
}

/// How near a press must land to something small, such as a mounting hole,
/// to pick it: a fingertip on iPad and iPhone, a few points with a pointer.
enum PointerSlop {
    #if os(iOS)
    static let hole: CGFloat = 16
    #else
    static let hole: CGFloat = 6
    #endif
}
