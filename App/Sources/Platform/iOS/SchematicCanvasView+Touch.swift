import UIKit

/// The schematic by touch: a finger on a symbol moves it, from a pin's end
/// draws a wire, and elsewhere pans; two fingers pan and pinch; two taps fit
/// the sheet; a long press on a connected pin offers to disconnect it.
/// Touches and drawing are flipped into the view's Y-up coordinates.
extension SchematicCanvasView: UIContextMenuInteractionDelegate {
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
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        drawContents(in: context, dirtyRect: CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    private func flipped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: bounds.height - point.y)
    }

    // MARK: Touches

    private enum Touching {
        case pressing(UITouch)
        case panning(UITouch, last: CGPoint, moved: Bool)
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

    private func middle(of touches: [UITouch]) -> (CGPoint, CGFloat) {
        let a = flipped(touches[0].location(in: self)), b = flipped(touches[1].location(in: self))
        return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), hypot(a.x - b.x, a.y - b.y))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let live = liveTouches(event)
        if live.count >= 2 {
            if case .pressing = touching { pointerCancelled() }
            let (middle, distance) = middle(of: live)
            touching = .pinching(middle: middle, distance: distance)
            return
        }
        guard let touch = touches.first, touching == nil else { return }
        let point = flipped(touch.location(in: self))
        if touchGrabs(at: point) {
            touching = .pressing(touch)
            pointerDown(at: point)
        } else {
            takeFocus()
            touching = .panning(touch, last: point, moved: false)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        switch touching {
        case .pressing(let touch)?:
            pointerDragged(to: flipped(touch.location(in: self)))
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
            pointerUp()
            touching = nil
        case .panning(let touch, _, let moved)? where touches.contains(touch):
            touching = nil
            guard !moved else { return }
            if touch.tapCount == 2 {
                zoomToFit()
            } else {
                // A tap selects the symbol under it, or on empty sheet
                // clears the selection, as a click does.
                pointerDown(at: flipped(touch.location(in: self)))
                pointerUp()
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

    // MARK: Menu

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let item = pinMenu(at: flipped(location)) else { return nil }
        return MenuAnchor.configuration(at: location, menu: UIMenu(children: [UIAction(title: item.title, image: UIImage(systemName: "scissors"), attributes: .destructive) { _ in item.action() }]))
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
