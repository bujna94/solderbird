import SwiftUI
import UIKit

/// A transparent layer over the 3D view that turns touches into the view's
/// own gestures, as the Mac's mouse does: one finger presses, drags (turns
/// the board or moves a part) and taps (twice to fit); two fingers pan and
/// pinch to zoom; a long press opens the menu. The iPad's pointer hovers,
/// its trackpad and mouse wheel zoom, and a hardware keyboard's keys work
/// once the view has been touched.
struct PointerInput: UIViewRepresentable {
    typealias Events = PointerEvents

    let events: Events

    func makeUIView(context: Context) -> PointerInputView {
        let view = PointerInputView()
        view.events = events
        return view
    }

    func updateUIView(_ view: PointerInputView, context: Context) {
        view.events = events
    }
}

final class PointerInputView: UIView, UIContextMenuInteractionDelegate {
    var events: PointerEvents?

    /// The one finger pressing, and where it went down.
    private var finger: (touch: UITouch, start: CGPoint)?
    /// Two fingers: where their middle started, and how far apart they were.
    private var pair: (start: CGPoint, distance: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        addInteraction(UIContextMenuInteraction(delegate: self))
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(scrolled(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.allowedTouchTypes = []
        addGestureRecognizer(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        addGestureRecognizer(pinch)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var canBecomeFirstResponder: Bool { true }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        becomeFirstResponder()
        let down = (event?.allTouches ?? touches).filter { $0.phase != .ended && $0.phase != .cancelled }
        if down.count == 1, let touch = down.first, finger == nil, pair == nil {
            let point = touch.location(in: self)
            finger = (touch, point)
            events?.down(point, [], touch.tapCount)
        } else if down.count >= 2, pair == nil {
            // A second finger takes over: whatever the first started is
            // undone, and the two pan and zoom.
            if finger != nil { events?.cancel() }
            finger = nil
            let (middle, distance) = Self.middle(of: Array(down.prefix(2)), in: self)
            pair = (middle, distance)
            events?.down(middle, .shift, 1)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let finger {
            let point = finger.touch.location(in: self)
            events?.drag(point, CGSize(width: point.x - finger.start.x, height: point.y - finger.start.y), [])
        } else if let pair, let touches = event?.allTouches?.filter({ $0.phase != .ended && $0.phase != .cancelled }), touches.count >= 2 {
            let (middle, distance) = Self.middle(of: Array(touches.prefix(2)), in: self)
            events?.drag(middle, CGSize(width: middle.x - pair.start.x, height: middle.y - pair.start.y), .shift)
            if pair.distance > 0, distance > 0 {
                events?.zoom(Float(pair.distance / distance))
                self.pair?.distance = distance
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let finger, touches.contains(finger.touch) {
            let point = finger.touch.location(in: self)
            events?.up(point, CGSize(width: point.x - finger.start.x, height: point.y - finger.start.y), [])
            self.finger = nil
        } else if let pair {
            events?.up(pair.start, .zero, .shift)
            self.pair = nil
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if finger != nil || pair != nil { events?.cancel() }
        finger = nil
        pair = nil
    }

    private static func middle(of touches: [UITouch], in view: UIView) -> (CGPoint, CGFloat) {
        let a = touches[0].location(in: view), b = touches[1].location(in: view)
        return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), hypot(a.x - b.x, a.y - b.y))
    }

    // MARK: Pointer, trackpad and wheel

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed: events?.hover(recognizer.location(in: self))
        default: events?.hover(nil)
        }
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        let delta = recognizer.translation(in: self).y
        recognizer.setTranslation(.zero, in: self)
        events?.zoom(exp(-Float(delta) * 0.005))
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        events?.zoom(1 / Float(max(recognizer.scale, 0.05)))
        recognizer.scale = 1
    }

    // MARK: Keys

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            let input = KeyInput(key)
            if input.modifiers.contains(.command), input.characters == "a" {
                events?.selectAll()
                handled = true
            } else if events?.key(input) == true {
                handled = true
            }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    // MARK: Menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = events?.menu(location) else { return nil }
        return MenuAnchor.configuration(at: location, menu: menu)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        MenuAnchor.preview(for: configuration, in: self)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration, dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        MenuAnchor.preview(for: configuration, in: self)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration, animator: (any UIContextMenuInteractionAnimating)?) {
        MenuAnchor.ended(in: self, animator: animator)
    }
}
