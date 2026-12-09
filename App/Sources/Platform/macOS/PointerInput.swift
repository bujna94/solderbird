import AppKit
import SwiftUI

/// A transparent layer over the 3D view that turns mouse, scroll and pinch
/// events into the view's own gestures. Handling them in AppKit means the
/// first click works without focusing the window, modifier keys come from the
/// event itself, and scrolling zooms only the view under the pointer.
struct PointerInput: NSViewRepresentable {
    typealias Events = PointerEvents

    let events: Events

    func makeNSView(context: Context) -> PointerInputView {
        let view = PointerInputView()
        view.events = events
        return view
    }

    func updateNSView(_ view: PointerInputView, context: Context) {
        view.events = events
    }
}

final class PointerInputView: NSView {
    var events: PointerInput.Events?
    private var pressLocation: CGPoint?
    private let hoverBubble = HoverBubble()

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if events?.key(KeyInput(event)) != true { super.keyDown(with: event) }
    }

    override func selectAll(_ sender: Any?) {
        events?.selectAll()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    private func translation(to point: CGPoint) -> CGSize {
        guard let start = pressLocation else { return .zero }
        return CGSize(width: point.x - start.x, height: point.y - start.y)
    }

    override func mouseDown(with event: NSEvent) {
        hoverBubble.hide()
        let point = location(of: event)
        pressLocation = point
        // Keys (Delete, R, F) then act on the 3D selection.
        window?.makeFirstResponder(self)
        events?.down(point, PointerModifiers(event.modifierFlags), event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = location(of: event)
        events?.drag(point, translation(to: point), PointerModifiers(event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        let point = location(of: event)
        events?.up(point, translation(to: point), PointerModifiers(event.modifierFlags))
        pressLocation = nil
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        events?.menu(location(of: event))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = location(of: event)
        events?.hover(point)
        hoverBubble.hover(events?.describe(point), at: point, in: self)
    }

    override func mouseExited(with event: NSEvent) {
        hoverBubble.hide()
        events?.hover(nil)
    }

    override func scrollWheel(with event: NSEvent) {
        hoverBubble.hide()
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
        events?.zoom(exp(-Float(delta) * 0.005))
    }

    override func magnify(with event: NSEvent) {
        hoverBubble.hide()
        events?.zoom(1 / Float(max(1 + event.magnification, 0.05)))
    }
}
