import AppKit

/// The schematic's mouse, trackpad and keyboard, from AppKit's events.
extension SchematicCanvasView {
    func setUpPlatform() {}

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func layout() {
        super.layout()
        layoutChanged()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: location(of: event)) }
    override func mouseExited(with event: NSEvent) { pointerExited() }
    override func mouseDown(with event: NSEvent) { pointerDown(at: location(of: event)) }
    override func mouseDragged(with event: NSEvent) { pointerDragged(to: location(of: event)) }
    override func mouseUp(with event: NSEvent) { pointerUp() }

    override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.command) {
            pan(by: CGSize(width: event.scrollingDeltaX, height: -event.scrollingDeltaY))
        } else {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 100 : event.scrollingDeltaY / 10
            zoom(by: pow(1.6, delta), around: location(of: event))
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: location(of: event))
    }

    override func smartMagnify(with event: NSEvent) {
        zoomToFit()
    }

    override func keyDown(with event: NSEvent) {
        if !keyPressed(KeyInput(event)) { super.keyDown(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item = pinMenu(at: location(of: event)) else { return nil }
        let menu = NSMenu()
        menu.addItem(ActionMenuItem(item.title, key: "", handler: item.action))
        return menu
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawContents(in: context, dirtyRect: dirtyRect)
    }
}
