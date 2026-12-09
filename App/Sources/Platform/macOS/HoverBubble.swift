import AppKit
import SwiftUI

/// What a part is, shown beside the pointer once it rests on the part.
/// Shows a ``HoverBubbleContent`` card over a view after the pointer has
/// rested for a moment, and takes it away as soon as anything changes.
@MainActor
final class HoverBubble {
    static let delay: TimeInterval = 0.5
    static let maxWidth: CGFloat = 280

    private(set) var content: HoverBubbleContent?
    private var timer: Timer?
    private var host: PassThroughHostingView<HoverBubbleCard>?

    var isShowing: Bool { host != nil }

    /// Shows `content` near `point` after the pause, or keeps what's showing
    /// if it's the same.
    func hover(_ content: HoverBubbleContent?, at point: CGPoint, in view: NSView) {
        guard content != self.content else { return }
        hide()
        self.content = content
        guard let content else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.delay, repeats: false) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view, self.content == content else { return }
                self.show(content, at: point, in: view)
            }
        }
    }

    func hide() {
        timer?.invalidate()
        timer = nil
        content = nil
        host?.removeFromSuperview()
        host = nil
    }

    private func show(_ content: HoverBubbleContent, at point: CGPoint, in view: NSView) {
        let host = PassThroughHostingView(rootView: HoverBubbleCard(content: content))
        var size = host.fittingSize
        if size.width - 2 * HoverBubbleCard.margin > Self.maxWidth {
            host.rootView = HoverBubbleCard(content: content, width: Self.maxWidth)
            size = host.fittingSize
        }
        // Below and to the right of the pointer, kept inside the view; the
        // card's margin (room for its shadow) counts towards the gap.
        let gap = 14 - HoverBubbleCard.margin
        var origin = CGPoint(x: point.x + gap, y: 0)
        if origin.x + size.width > view.bounds.maxX { origin.x = point.x - gap - size.width }
        if view.isFlipped {
            origin.y = point.y + gap
            if origin.y + size.height > view.bounds.maxY { origin.y = point.y - gap - size.height }
        } else {
            origin.y = point.y - gap - size.height
            if origin.y < view.bounds.minY { origin.y = point.y + gap }
        }
        origin.x = max(view.bounds.minX, origin.x)
        host.frame = CGRect(origin: origin, size: size)
        view.addSubview(host)
        self.host = host
    }
}

/// A hosting view the mouse goes straight through, to the canvas under it.
final class PassThroughHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct HoverBubbleCard: View {
    /// Room around the card for its shadow.
    static let margin: CGFloat = 8
    let content: HoverBubbleContent
    var width: CGFloat?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(content.title)
                .font(.callout.weight(.semibold))
            if let detail = content.detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            if let package = content.package {
                Text(package)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            if let pin = content.pin {
                Label(pin, systemImage: "smallcircle.filled.circle")
                    .font(.caption)
            }
            if let reason = content.reason {
                Label(reason, systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
        }
        .fixedSize(horizontal: width == nil, vertical: true)
        .frame(width: width.map { $0 - 20 }, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control).strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .padding(Self.margin)
    }
}
