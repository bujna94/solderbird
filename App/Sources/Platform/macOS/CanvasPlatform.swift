import AppKit
import SwiftUI

typealias PlatformEdgeInsets = NSEdgeInsets
typealias PlatformHostingView = NSHostingView

extension NSEdgeInsets {
    func isSame(as other: NSEdgeInsets) -> Bool { NSEdgeInsetsEqual(self, other) }
}

/// A one-line field placed over a canvas (a distance, board text).
typealias CanvasTextField = NSTextField

extension NSTextField {
    static func make(text: String, placeholder: String?, size: CGFloat, monospacedDigits: Bool = false, accessibilityLabel: String, delegate: NSTextFieldDelegate) -> NSTextField {
        let field = NSTextField(string: text)
        field.font = monospacedDigits ? .monospacedDigitSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size, weight: .medium)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.placeholderString = placeholder
        field.delegate = delegate
        field.setAccessibilityLabel(accessibilityLabel)
        return field
    }

    var textValue: String { stringValue }
}

extension NSView {
    /// Gives this view the keyboard.
    func takeFocus() {
        window?.makeFirstResponder(self)
    }

    /// Starts typing in `field`.
    func focus(_ field: NSTextField, selectingAll: Bool) {
        window?.makeFirstResponder(field)
        if selectingAll { field.currentEditor()?.selectAll(nil) }
    }

    /// Puts a subview at `rect`, in this view's Y-up coordinates.
    func place(_ view: NSView, _ rect: CGRect) {
        if view.frame != rect { view.frame = rect }
    }
}
