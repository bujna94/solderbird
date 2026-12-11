import UIKit

/// The 2D board by touch: a tap selects a part, text or copper, and a finger
/// on what's selected drags it; anywhere else a finger pans, so the board
/// moves without dragging parts by accident, and a tap on empty board
/// clears the selection; two fingers
/// pan and pinch to zoom, two taps on empty board fit it; a long press opens
/// the part menu. The iPad's pointer hovers, its trackpad scrolls and
/// pinches, and a hardware keyboard has the Mac's keys.
///
/// UIKit's Y axis points down; the view works Y up, as on the Mac, so
/// touches and drawing are flipped here.
extension BoardCanvasView: UITextFieldDelegate, UIContextMenuInteractionDelegate {
    func setUpPlatform() {
        isOpaque = true
        isMultipleTouchEnabled = true
        contentMode = .redraw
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

    override var canBecomeFirstResponder: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutChanged()
        updateRepairPill()
        updateHolePill()
    }

    override func setNeedsDisplay() {
        super.setNeedsDisplay()
        // The re-route pill follows what's drawn.
        setNeedsLayout()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        windowWillChange(toNone: newWindow == nil)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        drawContents(in: context, dirtyRect: flipped(rect))
        context.restoreGState()
    }

    /// A UIKit point or rectangle in the view's Y-up coordinates.
    private func flipped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: bounds.height - point.y)
    }

    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Touches

    /// What the touches on the board are doing.
    private enum Touching {
        /// One finger, handed to the board's own press and drag.
        case pressing(UITouch)
        /// One finger on empty board: a tap, or a pan once it moves.
        case panning(UITouch, last: CGPoint, moved: Bool)
        /// Two fingers: their middle and how far apart they were.
        case pinching(middle: CGPoint, distance: CGFloat)
    }

    private static var touching: [ObjectIdentifier: Touching] = [:]

    private var touching: Touching? {
        get { Self.touching[ObjectIdentifier(self)] }
        set { Self.touching[ObjectIdentifier(self)] = newValue }
    }

    private func liveTouches(_ event: UIEvent?) -> [UITouch] {
        (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let live = liveTouches(event)
        if live.count >= 2 {
            // A second finger: whatever the first started stops, and the two
            // pan and zoom.
            if case .pressing = touching { pointerCancelled() }
            let (middle, distance) = middle(of: live)
            touching = .pinching(middle: middle, distance: distance)
            return
        }
        guard let touch = touches.first, touching == nil else { return }
        let point = flipped(touch.location(in: self))
        if touchGrabs(at: point) {
            touching = .pressing(touch)
            pointerDown(at: point, clickCount: touch.tapCount, modifiers: [])
        } else {
            takeFocus()
            touching = .panning(touch, last: point, moved: false)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        switch touching {
        case .pressing(let touch)?:
            pointerDragged(to: flipped(touch.location(in: self)), modifiers: [])
        case .panning(let touch, let last, let moved)?:
            let point = flipped(touch.location(in: self))
            let delta = CGSize(width: point.x - last.x, height: point.y - last.y)
            guard moved || hypot(delta.width, delta.height) > 4 else { return }
            pan(by: delta)
            touching = .panning(touch, last: point, moved: true)
        case .pinching(let start, let distance)?:
            let live = liveTouches(event)
            guard live.count >= 2 else { return }
            let (middle, newDistance) = middle(of: live)
            pan(by: CGSize(width: middle.x - start.x, height: middle.y - start.y))
            if distance > 0, newDistance > 0 { zoom(by: newDistance / distance, around: middle) }
            touching = .pinching(middle: middle, distance: newDistance)
        case nil:
            break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        switch touching {
        case .pressing(let touch)? where touches.contains(touch):
            pointerUp(at: flipped(touch.location(in: self)))
            touching = nil
        case .panning(let touch, _, let moved)? where touches.contains(touch):
            touching = nil
            guard !moved else { return }
            let point = flipped(touch.location(in: self))
            if touch.tapCount == 2 {
                zoomToFit(animated: true)
            } else {
                // A tap selects what's under it, or on empty board clears
                // the selection, as a click does.
                pointerDown(at: point, clickCount: 1, modifiers: [])
                pointerUp(at: point)
            }
        case .pinching?:
            if liveTouches(event).count < 2 { touching = nil }
        default:
            break
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if case .pressing = touching { pointerCancelled() }
        touching = nil
    }

    /// The middle of the first two touches, Y up, and how far apart they are.
    private func middle(of touches: [UITouch]) -> (CGPoint, CGFloat) {
        let a = flipped(touches[0].location(in: self)), b = flipped(touches[1].location(in: self))
        return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), hypot(a.x - b.x, a.y - b.y))
    }

    // MARK: Pointer, trackpad and keyboard

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed: pointerMoved(to: flipped(recognizer.location(in: self)))
        default: pointerExited()
        }
    }

    @objc private func scrolled(_ recognizer: UIPanGestureRecognizer) {
        let delta = recognizer.translation(in: self)
        recognizer.setTranslation(.zero, in: self)
        pan(by: CGSize(width: delta.x, height: -delta.y))
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        zoom(by: recognizer.scale, around: flipped(recognizer.location(in: self)))
        recognizer.scale = 1
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            guard let key = press.key else { continue }
            if keyPressed(KeyInput(key)) { handled = true }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func selectAll(_ sender: Any?) {
        selectEverything()
    }

    // MARK: Menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let menu = partMenu(at: flipped(location)) else { return nil }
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

    // MARK: Fields

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        if field === textField { commitTextField() } else if field === dimensionField { commitDimensionField() }
        return false
    }

    /// Focus moving elsewhere drops a distance being typed; board text is
    /// added, as Return does.
    func textFieldDidEndEditing(_ field: UITextField) {
        if field === textField {
            commitTextField()
        } else if field === dimensionField {
            cancelDimension()
        }
    }
}
