import SwiftUI
import UIKit

typealias PlatformEdgeInsets = UIEdgeInsets

extension UIEdgeInsets {
    func isSame(as other: UIEdgeInsets) -> Bool { self == other }
}

extension UIView {
    /// AppKit's way of asking for a redraw.
    var needsDisplay: Bool {
        get { false }
        set { if newValue { setNeedsDisplay() } }
    }
}

/// SwiftUI content in a canvas, as AppKit's NSHostingView puts it.
final class PlatformHostingView<Content: View>: UIView {
    private let controller: UIHostingController<Content>

    var rootView: Content {
        get { controller.rootView }
        set { controller.rootView = newValue }
    }

    init(rootView: Content) {
        controller = UIHostingController(rootView: rootView)
        super.init(frame: .zero)
        controller.view.backgroundColor = .clear
        addSubview(controller.view)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    var fittingSize: CGSize {
        controller.sizeThatFits(in: UIView.layoutFittingExpandedSize)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        controller.view.frame = bounds
    }
}

/// A one-line field placed over a canvas (a distance, board text).
typealias CanvasTextField = UITextField

extension UITextField {
    static func make(text: String, placeholder: String?, size: CGFloat, monospacedDigits: Bool = false, accessibilityLabel: String, delegate: UITextFieldDelegate) -> UITextField {
        let field = UITextField()
        field.text = text
        field.font = monospacedDigits ? .monospacedDigitSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size, weight: .medium)
        field.textAlignment = .center
        field.borderStyle = .roundedRect
        field.placeholder = placeholder
        field.returnKeyType = .done
        field.autocorrectionType = .no
        if monospacedDigits { field.keyboardType = .decimalPad }
        field.delegate = delegate
        field.accessibilityLabel = accessibilityLabel
        return field
    }

    var textValue: String { text ?? "" }
}

extension UIView {
    /// Gives this view the keyboard.
    func takeFocus() {
        becomeFirstResponder()
    }

    /// Starts typing in `field`.
    func focus(_ field: UITextField, selectingAll: Bool) {
        field.becomeFirstResponder()
        if selectingAll { field.selectAll(nil) }
    }

    /// Puts a subview at `rect`, given in Y-up coordinates as on the Mac.
    func place(_ view: UIView, _ rect: CGRect) {
        let frame = CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        if view.frame != frame { view.frame = frame }
    }
}

/// iPad and iPhone show no hover card yet; the part's details are in the
/// inspector once it's tapped.
@MainActor
final class HoverBubble {
    var content: HoverBubbleContent? { nil }
    func hover(_ content: HoverBubbleContent?, at point: CGPoint, in view: UIView) {}
    func hide() {}
}
