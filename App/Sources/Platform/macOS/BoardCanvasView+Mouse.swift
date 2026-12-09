import AppKit

/// The 2D board's mouse, trackpad and keyboard, from AppKit's events.
extension BoardCanvasView {
    func setUpPlatform() {}

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func layout() {
        super.layout()
        layoutChanged()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        windowWillChange(toNone: newWindow == nil)
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseDown(with event: NSEvent) {
        pointerDown(at: location(of: event), clickCount: event.clickCount, modifiers: PointerModifiers(event.modifierFlags))
    }

    override func mouseDragged(with event: NSEvent) {
        pointerDragged(to: location(of: event), modifiers: PointerModifiers(event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        pointerUp(at: location(of: event))
    }

    override func mouseMoved(with event: NSEvent) {
        pointerMoved(to: location(of: event))
    }

    override func mouseExited(with event: NSEvent) {
        pointerExited()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        partMenu(at: location(of: event))
    }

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
        zoomToFit(animated: true)
    }

    override func keyDown(with event: NSEvent) {
        if !keyPressed(KeyInput(event)) { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) {
        cancelCurrent()
    }

    override func selectAll(_ sender: Any?) {
        selectEverything()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        updateRepairPill()
        updateHolePill()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawContents(in: context, dirtyRect: dirtyRect)
    }
}
