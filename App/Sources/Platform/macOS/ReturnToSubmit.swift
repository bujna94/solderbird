import AppKit
import SwiftUI

extension View {
    /// Return sends what's written; Shift-Return starts a new line. Return
    /// still confirms text being composed in an input method first.
    func returnToSubmit(_ submit: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: .down) { press in
            // The window the key went to; system windows (input method
            // panels and the like) can hold the current event but no text,
            // and another window can have its own text still focused.
            let windows = ([NSApp.currentEvent?.window, NSApp.keyWindow].compactMap { $0 } + NSApp.windows).filter(\.isKeyWindow)
            let text = windows.lazy.compactMap { $0.firstResponder as? NSTextView }.first
            if text?.hasMarkedText() == true { return .ignored }
            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) {
                // A text view makes the new line itself; a field's editor
                // would end editing instead, so it gets one put in.
                guard let text, text.isFieldEditor else { return .ignored }
                text.insertNewlineIgnoringFieldEditor(nil)
            } else {
                submit()
            }
            return .handled
        }
    }
}
