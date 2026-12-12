import PCBCore
import PCBRules
import SwiftUI

/// When a part with tracks moves, its tracks stay where they were: the
/// pieces that now lead nowhere are drawn red and dashed, and a pill beside
/// the part offers to re-route just the connections the move broke.
extension BoardCanvasView {
    /// The analysis, if it's of the design shown (a stale one would mark the
    /// wrong pieces).
    private var currentAnalysis: DesignAnalysis? {
        guard let analysis, let editor, analysis.revision == editor.document.revision else { return nil }
        return analysis
    }

    var currentDeadCopper: DeadCopper {
        currentAnalysis?.deadCopper ?? DeadCopper()
    }

    var currentBrokenConnections: BrokenConnections? {
        guard let broken = currentAnalysis?.brokenConnections(in: design, moved: movedParts), !broken.isEmpty else { return nil }
        return broken
    }

    /// Remembers the parts a change moved, rotated or flipped, if it moved any.
    func noteMoves(from old: Design) {
        let before = Dictionary(old.parts.map { ($0.id, $0.placement) }, uniquingKeysWith: { first, _ in first })
        let moved = Set(design.parts.filter { part in before[part.id].map { $0 != part.placement } ?? false }.map(\.id))
        if !moved.isEmpty { movedParts = moved }
    }

    /// Shows, updates or takes away the pill, above what it's about (below
    /// when there's no room above), kept inside the view.
    func updateRepairPill() {
        guard let editor, let broken = currentBrokenConnections, broken.nets != dismissedRepair, !isDraggingParts,
              let anchor = repairAnchor(for: broken)
        else {
            repairPill?.removeFromSuperview()
            repairPill = nil
            return
        }
        let activity = self.activity
        let pill = RepairPill(
            connections: broken.connections,
            busy: activity == RepairPill.busyTitle,
            blocked: activity != nil,
            compact: pillDock != nil,
            repair: { [weak editor] in editor?.repair(broken) },
            dismiss: { [weak self] in
                self?.dismissedRepair = broken.nets
                self?.needsDisplay = true
            }
        )
        let host: PlatformHostingView<RepairPill>
        if let existing = repairPill {
            host = existing
            if host.rootView != pill { host.rootView = pill }
        } else {
            host = PlatformHostingView(rootView: pill)
            addSubview(host)
            repairPill = host
        }
        let size = host.fittingSize
        if let pillDock {
            place(host, pillDock.frame(for: size, width: bounds.width))
            return
        }
        let low = viewPoint(anchor.min), high = viewPoint(anchor.max)
        let margin: CGFloat = 4, gap: CGFloat = 4
        var y = high.y + gap
        if y + size.height > bounds.maxY - margin { y = low.y - gap - size.height }
        y = min(max(y, bounds.minY + margin), bounds.maxY - size.height - margin)
        let x = min(max((low.x + high.x) / 2 - size.width / 2, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - size.width - margin))
        place(host, CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height))
    }

    /// Shows, updates or takes away the hole pill, above the picked holes.
    func updateHolePill() {
        let holes = design.board.holes.filter { selectedHoles.contains($0.id) }
        guard let editor, tool == .select, !holes.isEmpty, !isDraggingParts,
              let anchor = Rect.bounding(holes.flatMap { hole in
                  let reach = Point.mm(hole.diameter.millimeters / 2, hole.diameter.millimeters / 2)
                  return [hole.position - reach, hole.position + reach]
              })
        else {
            holePill?.removeFromSuperview()
            holePill = nil
            return
        }
        let pill = HolePill(count: holes.count) { [weak editor] in editor?.deleteSelection() }
        let host: PlatformHostingView<HolePill>
        if let existing = holePill {
            host = existing
            if host.rootView != pill { host.rootView = pill }
        } else {
            host = PlatformHostingView(rootView: pill)
            addSubview(host)
            holePill = host
        }
        let size = host.fittingSize
        let low = viewPoint(anchor.min), high = viewPoint(anchor.max)
        let margin: CGFloat = 4, gap: CGFloat = 2
        var y = high.y + gap
        if y + size.height > bounds.maxY - margin { y = low.y - gap - size.height }
        y = min(max(y, bounds.minY + margin), bounds.maxY - size.height - margin)
        let x = min(max((low.x + high.x) / 2 - size.width / 2, bounds.minX + margin), max(bounds.minX + margin, bounds.maxX - size.width - margin))
        place(host, CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height))
    }

    /// The moved parts the broken nets are on, or else the broken pieces.
    private func repairAnchor(for broken: BrokenConnections) -> Rect? {
        var points: [Point] = []
        for part in design.parts where broken.parts.contains(part.id) {
            if let courtyard = design.courtyard(of: part) {
                let bounds = courtyard.bounds
                points += [bounds.min, bounds.max]
            } else {
                points.append(part.placement.position)
            }
        }
        if points.isEmpty {
            for track in design.tracks where broken.tracks.contains(track.id) { points += [track.start, track.end] }
        }
        return Rect.bounding(points)
    }
}

/// Where the re-route pill sits on iPhone and iPad: centred just under the
/// view switcher, clear of the Undo buttons, rather than beside the part.
struct PillDock: Equatable {
    /// The top of the pill's capsule, in the view.
    var top: CGFloat
    /// Where the open space between the cards starts and ends, from each side.
    var leading: CGFloat
    var trailing: CGFloat
    /// What's covered at the start of that space (the Undo buttons).
    var covered: CGFloat

    /// The frame for a pill `size` big, shadow margin included, in a view
    /// `width` wide.
    func frame(for size: CGSize, width: CGFloat) -> CGRect {
        let margin = RepairPill.margin
        var x = (leading + width - trailing - size.width) / 2
        x = min(x, width - trailing - size.width + margin)
        x = max(x, leading + covered - margin)
        return CGRect(x: x.rounded(), y: (top - margin).rounded(), width: size.width, height: size.height)
    }
}

/// "3 connections broken · Re-route these 3".
struct RepairPill: View, Equatable {
    static let busyTitle = "Re-routing…"
    /// Room around the pill for its shadow.
    static let margin: CGFloat = 8

    /// Connections missing; 0 when only loose pieces of track are left.
    let connections: Int
    /// Re-routing them now.
    let busy: Bool
    /// Another job is running.
    let blocked: Bool
    /// Docked on a phone's narrow screen: the button just says "Re-route".
    var compact = false
    let repair: () -> Void
    let dismiss: () -> Void

    nonisolated static func == (lhs: RepairPill, rhs: RepairPill) -> Bool {
        lhs.connections == rhs.connections && lhs.busy == rhs.busy && lhs.blocked == rhs.blocked && lhs.compact == rhs.compact
    }

    private var title: String {
        switch connections {
        case 0: "Loose track ends"
        case 1: "1 connection broken"
        default: "\(connections) connections broken"
        }
    }

    private var action: String {
        if busy { return Self.busyTitle }
        if compact { return connections == 0 ? "Remove" : "Re-route" }
        switch connections {
        case 0: return "Remove Them"
        case 1: return "Re-route It"
        default: return "Re-route These \(connections)"
        }
    }

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            Circle()
                .fill(Color(platform: Theme.Canvas.broken))
                .frame(width: 8, height: 8)
                .background(Circle().fill(Color(platform: Theme.Canvas.broken).opacity(0.18)).frame(width: 14, height: 14))
            Text(title)
                .font(.callout.weight(.semibold))
                .fixedSize()
            Button(action: repair) {
                Text(action)
                    .fixedSize()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .disabled(busy || blocked)
            .help(connections == 0 ? "Remove the pieces of track that lead nowhere" : "Remove the broken pieces and route just these connections again")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Hide (the broken pieces stay red)")
            .accessibilityLabel("Hide")
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        .padding(RepairPill.margin)
    }
}
