import AppKit
import PCBCore
import PCBLibrary
import SwiftUI

/// The 3D bubble for a library part, in a small window of its own beside the
/// library. Unlike a popover it never takes the click meant for the list or
/// the board: a click anywhere else goes through and closes it, and dragging
/// inside it turns the part.
@MainActor
final class PartPreviewPanel {
    static let shared = PartPreviewPanel()

    private var panel: NSPanel?
    private var partID: String?
    private var monitor: Any?
    private var hiding: Task<Void, Never>?
    /// Whether the pointer is on the bubble, which keeps it open after the
    /// pointer leaves the row for it.
    private var pointerInside = false

    /// Shows `part` beside `row`, a frame in `window`'s SwiftUI (top-left)
    /// coordinates.
    func show(_ part: LibraryPart, library: PartLibrary, beside row: CGRect, in window: NSWindow) {
        hiding?.cancel()
        guard partID != part.id || panel == nil else { return }
        close()
        let content = PartPreviewBubble(part: part, library: library) { [weak self] inside in
            self?.pointerInside = inside
            if inside { self?.hiding?.cancel() } else { self?.hideSoon() }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator, lineWidth: 0.5))
        let host = FirstClickHostingView(rootView: content)
        let size = host.fittingSize

        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = host

        // To the right of the row, level with it, kept on the screen.
        guard let contentHeight = window.contentView?.bounds.height else { return }
        let rowOnScreen = window.convertToScreen(CGRect(x: row.minX, y: contentHeight - row.maxY, width: row.width, height: row.height))
        var origin = CGPoint(x: rowOnScreen.maxX + 10, y: rowOnScreen.midY - size.height / 2)
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            origin.y = min(max(origin.y, visible.minY + 8), visible.maxY - size.height - 8)
            origin.x = min(origin.x, visible.maxX - size.width - 8)
        }
        panel.setFrameOrigin(origin)
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        partID = part.id

        // A click or scroll anywhere else closes it, and still does what
        // it was meant to.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            if event.window !== self?.panel { self?.close() }
            return event
        }
    }

    /// Closes it shortly after the pointer leaves the row, unless it moves
    /// onto the bubble.
    func hideSoon() {
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, !self.pointerInside else { return }
            self.close()
        }
    }

    func close() {
        hiding?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        panel = nil
        partID = nil
        pointerInside = false
    }
}

/// Takes the first click in a window that isn't key, so a drag on the
/// bubble turns the part straight away.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
