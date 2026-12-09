import SwiftUI

extension View {
    /// Return on a hardware keyboard sends what's written; Shift-Return
    /// starts a new line.
    func returnToSubmit(_ submit: @escaping () -> Void) -> some View {
        onKeyPress(.return, phases: .down) { press in
            if press.modifiers.contains(.shift) || press.modifiers.contains(.option) { return .ignored }
            submit()
            return .handled
        }
    }
}
