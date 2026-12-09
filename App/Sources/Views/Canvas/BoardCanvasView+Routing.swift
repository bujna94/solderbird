import SwiftUI
import PCBCore

/// A track being drawn: committed segments so far plus where the next one
/// would go.
struct RouteState {
    var net: ID<Net>?
    var startPin: PinReference?
    var layer: CopperLayer
    var width: Length
    /// Vertices of the run on the current layer, starting at the last via or
    /// the start point.
    var points: [Point]
    var tracks: [Track] = []
    var vias: [Via] = []
    /// The vertices of the run that ended at each via, so stepping back over
    /// a via goes on into that run.
    var earlierRuns: [[Point]] = []
    /// The snapped point the preview leads to.
    var target: Point
    /// Diagonal first, then straight; toggled with "/".
    var diagonalFirst = false

    var end: Point { points.last! }
}

/// What the cursor is over while routing.
private struct RouteTarget {
    var point: Point
    var pad: PadInstance?
    var net: ID<Net>?
    /// True when the target ends the route (a pad, track or via).
    var terminates: Bool
}

extension BoardCanvasView {
    static let routingGrid = Length.mm(0.1)

    // MARK: Starting and ending

    func routeMouseDown(at location: CGPoint, clickCount: Int) {
        guard let editor else { return }
        let point = boardPoint(location)
        let target = routeTarget(at: point, layer: route?.layer ?? editor.activeLayer)

        guard var route else {
            startRoute(at: target)
            return
        }

        if clickCount > 1 {
            finishRoute()
            return
        }

        // A single-sided pad on the other side can't be reached without a via.
        if let pad = target.pad, !pad.layers.contains(route.layer) {
            let side = pad.layers.sorted().first.map { Theme.Board.layerName($0, of: design.board.stackup) } ?? "other"
            editor.show("That pad is on the \(side) layer. Press V to add a via first.")
            return
        }

        // Ending on something of another net would short two nets.
        if let net = target.net, let routeNet = route.net, net != routeNet, target.terminates {
            let names = [routeNet, net].compactMap { design.net($0)?.name }
            editor.show("That would connect \(names.joined(separator: " to ")). Finish on a pad of the same net.")
            return
        }

        route.target = target.point
        appendPreview(to: &route)
        self.route = route

        if target.terminates, target.pad?.pin != route.startPin || route.tracks.count > 0 {
            finishRoute(endPin: target.pad?.pin, endNet: target.net)
        }
        updateRouteStatus()
        needsDisplay = true
    }

    private func startRoute(at target: RouteTarget) {
        guard let editor else { return }
        var layer = editor.activeLayer
        if let pad = target.pad, !pad.layers.contains(layer), let padLayer = pad.layers.sorted().first {
            // Starting on a single-sided pad routes on that pad's side.
            layer = padLayer
            editor.activeLayer = padLayer
        }
        route = RouteState(
            net: target.net,
            startPin: target.pad?.pin,
            layer: layer,
            width: defaultWidth(for: target.net),
            points: [target.point],
            target: target.point
        )
        updateRouteStatus()
        needsDisplay = true
    }

    /// Commits the route. Ending on a pad joins the two pins into one net;
    /// ending on a via or track joins that copper's net.
    func finishRoute(endPin: PinReference? = nil, endNet: ID<Net>? = nil) {
        guard let route, let editor else { return }
        self.route = nil
        editor.routeStatus = nil
        needsDisplay = true
        guard !route.tracks.isEmpty || !route.vias.isEmpty else { return }

        let tracks = route.tracks, vias = route.vias
        let startPin = route.startPin, startNet = route.net
        editor.perform(DesignEdit(name: "Route Track") { design in
            var net: ID<Net>?
            if let start = startPin, let end = endPin, start != end {
                try DesignEdit.connect(start, end).apply(to: &design)
                net = design.netsByPin[start]
            } else {
                let pin = startPin ?? endPin
                let known = startNet ?? endNet ?? pin.flatMap { design.netsByPin[$0] }
                if let pin, design.netsByPin[pin] == nil {
                    if let known, let index = design.nets.firstIndex(where: { $0.id == known }) {
                        design.nets[index].pins.append(pin)
                    } else {
                        design.nets.append(Net(name: design.nextNetName(), pins: [pin]))
                    }
                }
                net = pin.flatMap { design.netsByPin[$0] } ?? known
            }
            let netTracks = tracks.map { track in var track = track; track.net = net; return track }
            let netVias = vias.map { via in var via = via; via.net = net; return via }
            try DesignEdit.addCopper(tracks: netTracks, vias: netVias).apply(to: &design)
        })
    }

    func cancelRoute() {
        route = nil
        editor?.routeStatus = nil
        needsDisplay = true
    }

    // MARK: Editing the route

    func routeMouseMoved(to location: CGPoint) {
        guard var route else { return }
        route.target = routeTarget(at: boardPoint(location), layer: route.layer).point
        self.route = route
        needsDisplay = true
    }

    /// Ends the current run with a via and continues on the other outer layer.
    func placeVia() {
        guard var route, let editor else { return }
        appendPreview(to: &route)
        let stackup = design.board.stackup
        let rules = design.board.rules
        let via = Via(
            net: route.net,
            position: route.end,
            drill: max(rules.minViaDrill, .mm(0.3)),
            diameter: max(rules.minViaDiameter, .mm(0.6)),
            span: .top ... .bottom(of: stackup)
        )
        route.vias.append(via)
        route.layer = route.layer == .top ? .bottom(of: stackup) : .top
        route.earlierRuns.append(route.points)
        route.points = [route.end]
        editor.activeLayer = route.layer
        self.route = route
        updateRouteStatus()
        needsDisplay = true
    }

    func removeLastSegment() {
        guard var route else { return }
        if route.points.count > 1 {
            route.points.removeLast()
            route.tracks.removeLast()
        } else if let via = route.vias.popLast() {
            route.layer = route.layer == .top ? .bottom(of: design.board.stackup) : .top
            editor?.activeLayer = route.layer
            route.points = route.earlierRuns.popLast() ?? [via.position]
        } else {
            cancelRoute()
            return
        }
        self.route = route
        updateRouteStatus()
        needsDisplay = true
    }

    func toggleRoutePosture() {
        route?.diagonalFirst.toggle()
        needsDisplay = true
    }

    /// The segments from the end of the route to its target, at 45° angles.
    func previewPoints(for route: RouteState) -> [Point] {
        let start = route.end, target = route.target
        let dx = target.x - start.x, dy = target.y - start.y
        let ax = dx.magnitude, ay = dy.magnitude
        guard ax != .zero, ay != .zero, ax != ay else { return start == target ? [] : [target] }
        let diagonal = min(ax, ay)
        let sx: Length = dx > .zero ? diagonal : -diagonal
        let sy: Length = dy > .zero ? diagonal : -diagonal
        let bend: Point
        if route.diagonalFirst {
            bend = Point(x: start.x + sx, y: start.y + sy)
        } else if ax > ay {
            bend = Point(x: target.x - sx, y: start.y)
        } else {
            bend = Point(x: start.x, y: target.y - sy)
        }
        return [bend, target]
    }

    private func appendPreview(to route: inout RouteState) {
        for point in previewPoints(for: route) where point != route.end {
            route.tracks.append(Track(net: route.net, layer: route.layer, start: route.end, end: point, width: route.width))
            route.points.append(point)
        }
    }

    // MARK: Targets

    private func routeTarget(at point: Point, layer: CopperLayer) -> RouteTarget {
        let slop = Length.mm(4 / scale)
        if let pad = design.padInstances().last(where: { $0.contour.contains(point) || $0.center.distance(to: point) < slop }) {
            return RouteTarget(point: pad.center, pad: pad, net: pad.net, terminates: true)
        }
        if let via = design.vias.last(where: { $0.position.distance(to: point) <= $0.diameter / 2 + slop }) {
            return RouteTarget(point: via.position, net: via.net, terminates: true)
        }
        for track in design.tracks where track.layer == layer {
            for end in [track.start, track.end] where end.distance(to: point) <= track.width / 2 + slop {
                return RouteTarget(point: end, net: track.net, terminates: true)
            }
        }
        let step = Self.routingGrid.nanometers
        func snap(_ value: Length) -> Length { .nm(Int64((Double(value.nanometers) / Double(step)).rounded()) * step) }
        return RouteTarget(point: Point(x: snap(point.x), y: snap(point.y)), terminates: false)
    }

    func defaultWidth(for net: ID<Net>?) -> Length {
        let minimum = design.board.rules.minTrackWidth
        let preferred: Length = switch net.flatMap({ design.net($0) })?.netClass {
        case .power?, .ground?, .highCurrent?: .mm(0.5)
        case .differentialPair?: .mm(0.2)
        default: .mm(0.25)
        }
        return max(preferred, minimum)
    }

    func updateRouteStatus() {
        guard let route, let editor else { return }
        let netName = route.net.flatMap { design.net($0)?.name } ?? "new net"
        let layer = Theme.Board.layerName(route.layer, of: design.board.stackup)
        editor.routeStatus = "Routing \(netName) on \(layer), \(route.width.description) — click to bend, V for a via, / to flip the corner, ⌫ to step back, Esc to cancel"
    }
}
