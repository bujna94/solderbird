import PCBCore

/// Routes a design's unrouted connections with tracks and vias.
///
/// The router lays a grid over the board (pitch from the design rules, fine
/// enough that two signal tracks fit two steps apart) on every copper layer
/// and finds each connection with A*: eight directions, turn costs, through
/// vias, and straight "escape" tracks from each pad's center to nearby grid
/// points so pads off the grid and fine-pitch pads are reachable. Nets compete
/// for space by negotiated congestion (PathFinder): every net is routed, the
/// connections whose copper crowds another net's are ripped up and rerouted
/// with the shared space made dearer each round (present and history costs),
/// until nothing crowds anything. Whatever still conflicts when that stops
/// improving is rerouted with other nets' copper as walls, and connections
/// that can't be made are reported, never forced.
///
/// Power, ground and high-current nets go first with wider tracks, narrowing
/// near pads too small for them. Each net joins its pads in Prim's order,
/// each connection teeing into the copper already routed; pads already joined
/// by copper or a filled pour aren't routed again, and a pad can drop a via
/// into its net's pour.
///
/// Every clearance is held exactly: grid points are checked against exact
/// shapes, obstacles are grown to cover the corners a grid step can clip, and
/// anything off the grid (escapes, cleaned-up shortcuts) is checked against
/// exact geometry. The result is clean under `DesignRuleChecker`.
///
/// Routing is a pure function of the design: the same design gives the same
/// copper, and the design isn't changed. Apply `RouteResult.edit` to add it.
public struct Autorouter: Sendable {
    public struct Options: Hashable, Sendable {
        /// Track width for signal and differential-pair nets.
        public var signalWidth: Length
        /// Track width for power, ground and high-current nets.
        public var powerWidth: Length
        /// Via drill; nil for the larger of the rules' minimum and 0.3 mm.
        public var viaDrill: Length?
        /// Via copper diameter; nil for the larger of the rules' minimum and 0.6 mm.
        public var viaDiameter: Length?
        /// Grid pitch; nil to derive it from the rules. It's capped below the
        /// closest two tracks may sit, which the clearance guarantees rely on.
        public var gridPitch: Length?
        /// Rounds of rip-up and reroute before conflicts are settled by force.
        public var maxIterations: Int
        /// What a via costs, as a length of track.
        public var viaCost: Length
        /// On boards with two or more layers, make tracks against a layer's
        /// preferred direction (horizontal on even layers, vertical on odd)
        /// slightly dearer, which leaves room for crossing nets.
        public var layerDirections: Bool
        /// Make tracks through other nets' pours dearer, so pours stay whole.
        public var avoidPours: Bool
        /// Make vias within a millimeter of fine-pitch pins dearer, leaving
        /// room for those pins' traces to get out.
        public var keepFanoutsClear: Bool

        public init(
            signalWidth: Length = .mm(0.25),
            powerWidth: Length = .mm(0.5),
            viaDrill: Length? = nil,
            viaDiameter: Length? = nil,
            gridPitch: Length? = nil,
            maxIterations: Int = 100,
            viaCost: Length = .mm(2.5),
            layerDirections: Bool = true,
            avoidPours: Bool = true,
            keepFanoutsClear: Bool = true
        ) {
            self.signalWidth = signalWidth
            self.powerWidth = powerWidth
            self.viaDrill = viaDrill
            self.viaDiameter = viaDiameter
            self.gridPitch = gridPitch
            self.maxIterations = maxIterations
            self.viaCost = viaCost
            self.layerDirections = layerDirections
            self.avoidPours = avoidPours
            self.keepFanoutsClear = keepFanoutsClear
        }
    }

    public struct Progress: Hashable, Sendable {
        public enum Phase: String, Hashable, Sendable {
            case preparing
            case routing
            case resolving
            case cleaningUp
            case finished
        }

        public var phase: Phase
        /// The rip-up-and-reroute round, from 1.
        public var iteration: Int
        public var maxIterations: Int
        /// Nets whose copper crowded another net's after the last round.
        public var conflictingNets: Int
        public var routedNets: Int
        public var totalNets: Int
        /// Rough share of the work done, 0…1.
        public var fraction: Double
        /// From 1; later attempts route the board again with relaxed options
        /// or another net order when something was left unrouted.
        public var attempt: Int = 1
    }

    public var options: Options
    /// The most grid points (over all layers) the router takes on: about
    /// 1.7 GB of working memory, a 490 mm square board on four layers. Node
    /// numbers also have to fit the search queue's 27 bits.
    public static let maximumGridNodes = 24_000_000
    /// Nets to route before all others, even power: ones a previous attempt
    /// left unrouted.
    var first: Set<ID<Net>> = []
    /// Pins a pour joined before routing that a previous attempt's tracks
    /// cut off: joined by tracks of their own this time, competing for room
    /// with every other net, rather than left to the pour.
    var detached: Set<PinReference> = []

    public init(options: Options = .init()) {
        self.options = options
    }

    /// Routes `nets` (every net when nil) of `design`. Runs off the caller's
    /// actor and stops early, returning no copper, when the task is cancelled.
    @concurrent
    public func route(_ design: Design, nets: Set<ID<Net>>? = nil, progress: (@Sendable (Progress) -> Void)? = nil) async -> RouteResult {
        routeSynchronously(design, nets: nets, progress: progress)
    }

    /// The work of `route`, on the current thread.
    func routeSynchronously(_ design: Design, nets: Set<ID<Net>>?, progress: (@Sendable (Progress) -> Void)?) -> RouteResult {
        var attempts = 1
        func reporting(_ attempt: Int) -> (@Sendable (Progress) -> Void)? {
            guard let progress else { return nil }
            return { update in
                var update = update
                update.attempt = attempt
                progress(update)
            }
        }
        var best = routeCompletely(design, nets: nets, progress: progress)
        guard !best.isBoardTooLarge else { return best }
        // The defaults make tidy boards, but on a dense one they can wall in
        // a fan-out (a 0.4 mm QFN among its support parts) or, on two layers
        // with a ground pour, leave one layer to route on. While anything is
        // left unrouted, relax them a step at a time and keep the best board:
        // first free layer directions, then a finer grid that may also cross
        // the pours.
        var relaxations: [Options] = []
        var free = options
        free.layerDirections = false
        if options.layerDirections { relaxations.append(free) }
        var fine = free
        fine.avoidPours = false
        fine.gridPitch = min(options.gridPitch ?? .mm(0.1), .mm(0.1))
        relaxations.append(fine)
        var bestOptions = options
        for relaxed in relaxations {
            guard !best.isCancelled, !best.unrouted.isEmpty, !Task.isCancelled else { break }
            attempts += 1
            let attempt = Autorouter(options: relaxed).routeCompletely(design, nets: nets, progress: reporting(attempts))
            guard !attempt.isCancelled, !Task.isCancelled else { return .cancelled(connections: best.statistics.connections) }
            if attempt.unrouted.count < best.unrouted.count { best = attempt; bestOptions = relaxed }
        }
        // Which net gets a crowded spot depends on the order nets go in.
        // Give what's still unrouted the first pick. And a pour net's pads
        // that tracks cut off from the pour (a ground pad boxed in by signal
        // tracks on a two-layer board) get tracks of their own next time,
        // which the other nets then have to make room for.
        let poured = Set(design.zones.compactMap(\.net))
        var first: Set<ID<Net>> = []
        var detached: Set<PinReference> = []
        var failed = best.unrouted
        // Each round detaches a few more pads, and a dense board can take
        // several before the last one fits; other nets get two rounds.
        for round in 0..<8 {
            guard !best.isCancelled, !best.unrouted.isEmpty, !Task.isCancelled else { break }
            let cutOff = Set(failed.filter { poured.contains($0.net) }.flatMap { [$0.from, $0.to] })
            let failedNets = Set(failed.map(\.net))
            let moreCutOff = !cutOff.isSubset(of: detached)
            guard moreCutOff || (round < 2 && !failedNets.isSubset(of: first)) else { break }
            first.formUnion(failedNets)
            detached.formUnion(cutOff)
            var router = Autorouter(options: bestOptions)
            router.first = first
            router.detached = detached
            attempts += 1
            let attempt = router.routeCompletely(design, nets: nets, progress: reporting(attempts))
            guard !attempt.isCancelled, !Task.isCancelled else { return .cancelled(connections: best.statistics.connections) }
            failed = attempt.unrouted
            if attempt.unrouted.count < best.unrouted.count { best = attempt }
        }
        if !best.isCancelled {
            progress?(Progress(phase: .finished, iteration: best.statistics.iterations, maxIterations: options.maxIterations, conflictingNets: 0, routedNets: 0, totalNets: 0, fraction: 1, attempt: attempts))
        }
        return best
    }

    private func routeCompletely(_ design: Design, nets: Set<ID<Net>>?, progress: (@Sendable (Progress) -> Void)?) -> RouteResult {
        let clock = ContinuousClock()
        let started = clock.now
        var result = routePass(design, nets: nets, checking: nets, progress: progress)
        guard !result.isCancelled else { return result }

        // Tracks can split a pour that joined pads before routing. Route
        // what came apart once more, with the first pass's copper fixed.
        let broken = Set(result.unrouted.map(\.net)).filter { result.netsFullyRouted.contains($0) }
        if !broken.isEmpty {
            var routedDesign = design
            routedDesign.tracks += result.tracks
            routedDesign.vias += result.vias
            // The repair's own tracks can split a pour too: what's left
            // unrouted is counted again over every net asked for.
            let repair = routePass(routedDesign, nets: broken, checking: nets, progress: progress)
            if repair.isCancelled || Task.isCancelled { return .cancelled(connections: result.statistics.connections) }
            if !repair.tracks.isEmpty || !repair.vias.isEmpty {
                result.tracks += repair.tracks
                result.vias += repair.vias
                result.unrouted = repair.unrouted
                result.statistics.iterations += repair.statistics.iterations
            }
        }
        result.statistics.duration = clock.now - started
        result.statistics.routedConnections = max(0, result.statistics.connections - result.unrouted.count)
        result.statistics.trackLength = result.tracks.reduce(.zero) { $0 + $1.start.distance(to: $1.end) }
        result.statistics.viaCount = result.vias.count
        return result
    }

    private func widthClasses(design: Design) -> (widths: [Double], signal: Int, power: Int, byNet: [ID<Net>: (width: Int, minimum: Int)]) {
        let minimum = Double(design.board.rules.minTrackWidth.nanometers)
        let signal = max(Double(options.signalWidth.nanometers), minimum)
        let power = max(Double(options.powerWidth.nanometers), minimum)
        // Nets with a known current get the width IPC-2221 asks for it on
        // outer copper, rounded up to a tenth of a millimeter, when that's
        // wider than their class's, and never fall back below it.
        var netWidths: [ID<Net>: (width: Double, minimum: Double)] = [:]
        // No track is wider than the board: a current that asks for more
        // (or a mistyped one) is the design checks' to report.
        let bounds = design.board.outline.contour.bounds
        let widest = max(minimum, Double(min(bounds.max.x - bounds.min.x, bounds.max.y - bounds.min.y).nanometers))
        for net in design.nets {
            guard let amps = net.current, amps > 0, amps.isFinite else { continue }
            // On the outer layers' thicker copper: these nets stay there.
            let required = min(widest, max(minimum, (Double(ConductorRules.trackWidth(forCurrent: amps, copper: ConductorRules.outerCopper).nanometers) / 100_000).rounded(.up) * 100_000))
            let base = [.power, .ground, .highCurrent].contains(net.netClass) ? power : signal
            netWidths[net.id] = (max(base, required), required)
        }
        // A current net narrows only near small pins, and as little as the pin
        // allows: a 1 mm neck where a pin is that wide (an 0805 capacitor's),
        // not the narrowest class.
        let neck = Double(ConductorRules.smallPinWidth.nanometers)
        let necks = netWidths.values.contains { $0.width > neck } ? [max(minimum, neck)] : []
        let widths = Array(Set([minimum, signal, power] + necks + netWidths.values.flatMap { [$0.width, $0.minimum] })).sorted()
        return (widths, widths.firstIndex(of: signal)!, widths.firstIndex(of: power)!, netWidths.mapValues { (widths.firstIndex(of: $0.width)!, widths.firstIndex(of: $0.minimum)!) })
    }

    /// Routes the nets in `scope` (all when nil) and reports what's left
    /// unconnected among the nets in `checked`: those include nets a pour
    /// joined before routing, which new tracks can cut apart.
    private func routePass(_ design: Design, nets scope: Set<ID<Net>>?, checking checked: Set<ID<Net>>?, progress: (@Sendable (Progress) -> Void)?) -> RouteResult {
        let rules = design.board.rules
        let viaDrill = options.viaDrill ?? max(rules.minViaDrill, .mm(0.3))
        let viaDiameter = max(options.viaDiameter ?? max(rules.minViaDiameter, .mm(0.6)), viaDrill + .mm(0.1))
        let (widths, signalClass, powerClass, netClasses) = widthClasses(design: design)
        let clearance = Double(rules.minClearance.nanometers)
        // Two signal tracks fit two steps apart; and a step must stay shorter
        // than the closest two of the narrowest tracks may sit, which the
        // clearance proof in `StaticMaps` relies on.
        let limit = 0.95 * (widths[0] + clearance)
        var pitch = min((widths[signalClass] + clearance) / 2, limit)
        if let requested = options.gridPitch { pitch = min(Double(requested.nanometers), limit) }
        pitch = max(20_000, (pitch / 1_000).rounded(.down) * 1_000)

        progress?(Progress(phase: .preparing, iteration: 0, maxIterations: options.maxIterations, conflictingNets: 0, routedNets: 0, totalNets: 0, fraction: 0))
        let problem = RoutingProblem(design: design, viaDrill: viaDrill, viaDiameter: viaDiameter)
        let scopeIndices = Set(problem.nets.indices.filter { checked?.contains(problem.nets[$0].id) ?? true }.map { Int32($0) })
        // Counted in floating point: on a huge board the count is beyond a
        // 32-bit integer (in the browser) before it can be compared.
        let grid = GridGeometry(box: problem.boardBox, pitch: pitch, layers: problem.layerCount)
        let gridNodes = Double(grid.width) * Double(grid.height) * Double(grid.layers) + Double(problem.pads.count) * Double(problem.layerCount)
        if gridNodes > Double(Self.maximumGridNodes) || problem.boardRings.isEmpty {
            let unrouted = unroutedConnections(design, problem: problem, nets: scopeIndices, added: [], [])
            var result = RouteResult(
                tracks: [],
                vias: [],
                unrouted: unrouted,
                statistics: RouteResult.Statistics(iterations: 0, connections: unrouted.count, routedConnections: 0, duration: .zero, gridPitch: .nm(Int64(pitch)), trackLength: .zero, viaCount: 0),
                isCancelled: false
            )
            result.isBoardTooLarge = !problem.boardRings.isEmpty
            return result
        }
        let pours = design.zones.isEmpty ? [] : filledPours(design, fills: ZoneFiller.fill(design), nets: design.nets)
        let detachedPads = detached.isEmpty ? [] : Set(problem.pads.indices.filter { problem.pads[$0].pin.map(detached.contains) ?? false })
        let groups = problem.padGroups(pours: pours, detached: detachedPads)
        let engine = RouterEngine(
            problem: problem,
            pours: pours,
            widths: widths,
            pitch: pitch,
            viaCost: Int(Double(options.viaCost.nanometers) / pitch * 100),
            layerPreferencePenalty: options.layerDirections ? 15 : 0,
            zonePenalty: options.avoidPours ? 40 : 0,
            keepFanoutsClear: options.keepFanoutsClear
        )
        engine.plans = makePlans(problem: problem, engine: engine, groups: groups, scope: scope, signalClass: signalClass, powerClass: powerClass, netClasses: netClasses)
        let connections = engine.plans.reduce(0) { $0 + $1.groups.count - 1 }
        let totalNets = engine.plans.count

        var iterations = 0
        var pending = Array(engine.plans.indices)
        var conflicted: [Int] = []
        var fewestConflicts = Int.max
        var lastImprovement = 0
        let maxIterations = max(1, options.maxIterations)
        for iteration in 1...maxIterations {
            iterations = iteration
            for (done, index) in pending.enumerated() {
                let previous = engine.routes[Int(engine.plans[index].net)]
                engine.ripUp(planIndex: index)
                let route = engine.route(planIndex: index, hard: false, keeping: previous)
                if engine.cancelled || Task.isCancelled { return .cancelled(connections: connections) }
                engine.commit(planIndex: index, route)
                if iteration == 1, done % 8 == 0 {
                    progress?(Progress(phase: .routing, iteration: 1, maxIterations: maxIterations, conflictingNets: 0, routedNets: done, totalNets: totalNets, fraction: 0.4 * Double(done) / Double(max(1, totalNets))))
                }
            }
            let flags = engine.conflictedNets(among: pending)
            conflicted = engine.plans.indices.filter { flags[Int(engine.plans[$0].net)] }
            progress?(Progress(phase: .routing, iteration: iteration, maxIterations: maxIterations, conflictingNets: conflicted.count, routedNets: totalNets - conflicted.count, totalNets: totalNets, fraction: 0.4 + 0.45 * Double(iteration) / Double(maxIterations)))
            if conflicted.isEmpty { break }
            // A few nets trading the same spot back and forth won't settle by
            // raising prices further; the final pass sorts them out. Dense
            // fan-outs can take twenty rounds or more to start improving
            // again, so give up only after a long stall.
            if conflicted.count < fewestConflicts {
                fewestConflicts = conflicted.count
                lastImprovement = iteration
            } else if iteration - lastImprovement >= 30 {
                break
            }
            pending = conflicted
            // Capped: beyond this a crowded step costs so much that every
            // search floods the whole board before taking it.
            engine.presentFactor = min(engine.presentFactor * 3 / 2 + 4, 16 * 48)
        }

        if !conflicted.isEmpty {
            // Settle what still conflicts: each net in turn, around everything
            // already placed.
            progress?(Progress(phase: .resolving, iteration: iterations, maxIterations: maxIterations, conflictingNets: conflicted.count, routedNets: totalNets - conflicted.count, totalNets: totalNets, fraction: 0.88))
            var previous: [Int: NetRoute] = [:]
            for index in conflicted { previous[index] = engine.routes[Int(engine.plans[index].net)] }
            /// Routes the conflicted nets in `order` around everything else;
            /// returns how many connections failed and the routes made.
            func settle(_ order: [Int]) -> (failures: Int, failed: [Int], routes: [(Int, NetRoute)]) {
                for index in conflicted { engine.ripUp(planIndex: index) }
                var failures = 0
                var failed: [Int] = []
                var routes: [(Int, NetRoute)] = []
                for index in order {
                    let route = engine.route(planIndex: index, hard: true, keeping: previous[index])
                    if engine.cancelled { break }
                    engine.commit(planIndex: index, route)
                    failures += route.failed.count
                    if !route.failed.isEmpty { failed.append(index) }
                    routes.append((index, route))
                }
                return (failures, failed, routes)
            }
            let first = settle(conflicted)
            if engine.cancelled || Task.isCancelled { return .cancelled(connections: connections) }
            if first.failures > 0 {
                // The order matters: a net placed early can wall in a later
                // one. Try again with the nets that failed going first.
                let second = settle(first.failed + conflicted.filter { !first.failed.contains($0) })
                if engine.cancelled || Task.isCancelled { return .cancelled(connections: connections) }
                if second.failures >= first.failures {
                    for index in conflicted { engine.ripUp(planIndex: index) }
                    for (index, route) in first.routes { engine.commit(planIndex: index, route) }
                }
            }
            var planOfNet: [Int32: Int] = [:]
            for (index, plan) in engine.plans.enumerated() { planOfNet[plan.net] = index }
            for index in conflicted where !(engine.routes[Int(engine.plans[index].net)]?.failed.isEmpty ?? true) {
                engine.rescue(planIndex: index, planOfNet: planOfNet)
                if engine.cancelled || Task.isCancelled { return .cancelled(connections: connections) }
            }
        }

        // Never hand back a short: any conflict left (from a rescue, or a kept
        // path a later net ran into) is rerouted strictly around everything
        // else, and what can't be is left unrouted instead.
        // Hard routes never create conflicts, so this ends quickly; the cap
        // only guards against a mistake.
        for _ in 0..<12 {
            let all = Array(engine.plans.indices)
            let flags = engine.conflictedNets(among: all)
            let remaining = all.filter { flags[Int(engine.plans[$0].net)] }
            if remaining.isEmpty { break }
            for index in remaining {
                let previous = engine.routes[Int(engine.plans[index].net)]
                engine.ripUp(planIndex: index)
                engine.commit(planIndex: index, engine.route(planIndex: index, hard: true, keeping: previous))
                if engine.cancelled || Task.isCancelled { return .cancelled(connections: connections) }
            }
        }

        progress?(Progress(phase: .cleaningUp, iteration: iterations, maxIterations: maxIterations, conflictingNets: 0, routedNets: totalNets, totalNets: totalNets, fraction: 0.92))
        var copper: [NetCopper] = []
        for index in engine.plans.indices {
            if let finished = engine.finish(planIndex: index) { copper.append(finished) }
        }
        if Task.isCancelled { return .cancelled(connections: connections) }

        var ids = IdentifierSource(design: design)
        var tracks: [Track] = []
        var vias: [Via] = []
        let bottom = CopperLayer(index: problem.layerCount - 1)
        for netCopper in copper {
            let netID = problem.nets[Int(netCopper.net)].id
            for run in netCopper.runs {
                for i in run.halves.indices where run.points[i] != run.points[i + 1] {
                    tracks.append(Track(
                        id: ids.next(),
                        net: netID,
                        layer: CopperLayer(index: run.layer),
                        start: run.points[i].point,
                        end: run.points[i + 1].point,
                        width: .nm(Int64((run.halves[i] * 2).rounded())),
                        origin: .ai
                    ))
                }
            }
            for via in netCopper.vias where viaIsNeeded(via, net: netCopper.net, runs: netCopper.runs, problem: problem, pours: pours) {
                vias.append(Via(
                    id: ids.next(),
                    net: netID,
                    position: via.point,
                    drill: viaDrill,
                    diameter: viaDiameter,
                    span: .top ... bottom,
                    origin: .ai
                ))
            }
        }

        var routedDesign = design
        routedDesign.tracks += tracks
        routedDesign.vias += vias
        let unrouted = unroutedConnections(routedDesign, problem: problem, nets: scopeIndices, added: tracks, vias)
        // Nets with nothing to route were whole before this pass; if one is
        // unrouted now, this pass's copper cut the pour that joined it.
        let planned = Set(engine.plans.map(\.net))
        let fullyRouted = Set(engine.plans.filter { engine.routes[Int($0.net)]?.failed.isEmpty ?? false }.map { problem.nets[Int($0.net)].id })
            .union(scopeIndices.subtracting(planned).map { problem.nets[Int($0)].id })

        return RouteResult(
            tracks: tracks,
            vias: vias,
            unrouted: unrouted,
            statistics: RouteResult.Statistics(
                iterations: iterations,
                connections: connections,
                routedConnections: max(0, connections - unrouted.count),
                duration: .zero,
                gridPitch: .nm(Int64(pitch)),
                trackLength: .zero,
                viaCount: vias.count
            ),
            isCancelled: false,
            netsFullyRouted: fullyRouted
        )
    }

    private func makePlans(problem: RoutingProblem, engine: RouterEngine, groups: [[PadGroup]], scope: Set<ID<Net>>?, signalClass: Int, powerClass: Int, netClasses: [ID<Net>: (width: Int, minimum: Int)]) -> [NetPlan] {
        var plans: [NetPlan] = []
        for (index, net) in problem.nets.enumerated() {
            if let scope, !scope.contains(net.id) { continue }
            let netGroups = groups[index]
            guard netGroups.count > 1 else { continue }
            // A group in a pour is as near as the pour, sampled every few
            // millimeters.
            let points: [[Vector]] = netGroups.map { group in
                var points = group.pads.map { problem.pads[$0].center } + group.existing.flatMap { problem.existing[$0].blob.core }
                for piece in group.pours {
                    let cells = engine.pourCells(pour: piece.pour, polygon: piece.polygon)
                    for index in stride(from: 0, to: cells.count, by: 25) {
                        points.append(engine.location(of: cells[index]).point)
                    }
                }
                return points
            }
            // Prim's algorithm from the group with the most copper.
            var root = 0
            for (i, group) in netGroups.enumerated() where group.pads.count + group.existing.count > netGroups[root].pads.count + netGroups[root].existing.count {
                root = i
            }
            var inTree = Array(repeating: false, count: netGroups.count)
            var best = Array(repeating: (distance: Double.infinity, parent: -1), count: netGroups.count)
            var order: [(group: Int, parent: Int)] = [(root, -1)]
            var length = 0.0
            var added = root
            inTree[root] = true
            for _ in 1..<netGroups.count {
                for (i, candidate) in points.enumerated() where !inTree[i] {
                    for a in points[added] {
                        for b in candidate {
                            let d = (a - b).length
                            if d < best[i].distance { best[i] = (d, added) }
                        }
                    }
                }
                var next = -1
                for i in netGroups.indices where !inTree[i] {
                    if next < 0 || best[i].distance < best[next].distance { next = i }
                }
                inTree[next] = true
                order.append((next, best[next].parent))
                length += best[next].distance
                added = next
            }
            let isPower = [.power, .ground, .highCurrent].contains(net.netClass)
            let widthClass = netClasses[net.id]?.width ?? (isPower ? powerClass : signalClass)
            var plan = NetPlan(
                net: Int32(index),
                groups: netGroups,
                order: order,
                widthClass: widthClass,
                groupClass: Array(repeating: widthClass, count: netGroups.count),
                unreachable: Array(repeating: false, count: netGroups.count),
                estimatedLength: length,
                rank: first.contains(net.id) ? -1 : isPower ? 0 : 1
            )
            if let classes = netClasses[net.id] {
                plan.minimumClass = classes.minimum
                if problem.layerCount > 2 { plan.layers = 1 | 1 << UInt64(problem.layerCount - 1) }
            }
            plans.append(plan)
        }
        // Power first (it gets the wide, direct paths), then short nets before
        // long ones.
        return plans.sorted { ($0.rank, $0.estimatedLength, $0.net) < ($1.rank, $1.estimatedLength, $1.net) }
    }
}

/// Pins of nets that copper (with pours refilled around the new tracks)
/// still doesn't join: a minimum spanning tree over each net's islands, like
/// the design rule checker's ratsnest.
func unroutedConnections(_ design: Design, problem: RoutingProblem, nets: Set<Int32>, added tracks: [Track], _ vias: [Via]) -> [RouteResult.Connection] {
    var items = problem.connectivityItems
    var netIndex: [ID<Net>: Int32] = [:]
    for (index, net) in design.nets.enumerated() where netIndex[net.id] == nil { netIndex[net.id] = Int32(index) }
    for track in tracks where track.layer.index < problem.layerCount {
        items.append(ConnectivityItem(
            net: track.net.flatMap { netIndex[$0] } ?? -1,
            blob: .capsule(Vector(track.start), Vector(track.end), radius: Double(track.width.nanometers) / 2),
            layers: 1 << UInt64(track.layer.index),
            pad: nil
        ))
    }
    for via in vias {
        items.append(ConnectivityItem(
            net: via.net.flatMap { netIndex[$0] } ?? -1,
            blob: .circle(Vector(via.position), radius: Double(via.diameter.nanometers) / 2),
            layers: problem.allLayers,
            pad: nil
        ))
    }
    let pours = design.zones.isEmpty ? [] : filledPours(design, fills: ZoneFiller.fill(design), nets: design.nets)
    var islands = connectedIslands(items, netCount: problem.nets.count, pours: pours)

    var result: [RouteResult.Connection] = []
    for net in nets.sorted() {
        var groupOfRoot: [Int: Int] = [:]
        var groups: [[Int]] = []
        for (index, item) in items.enumerated() where item.net == net {
            guard let pad = item.pad else { continue }
            let root = islands.find(index)
            if let group = groupOfRoot[root] {
                groups[group].append(pad)
            } else {
                groupOfRoot[root] = groups.count
                groups.append([pad])
            }
        }
        guard groups.count > 1 else { continue }
        var inTree = Array(repeating: false, count: groups.count)
        var best = Array(repeating: (distance: Double.infinity, from: 0, to: 0), count: groups.count)
        var added = 0
        for _ in 1..<groups.count {
            inTree[added] = true
            for from in groups[added] {
                for (group, members) in groups.enumerated() where !inTree[group] {
                    for to in members {
                        let d = (problem.pads[to].center - problem.pads[from].center).length
                        if d < best[group].distance { best[group] = (d, from, to) }
                    }
                }
            }
            var next = -1
            for group in groups.indices where !inTree[group] {
                if next < 0 || best[group].distance < best[next].distance { next = group }
            }
            let line = best[next]
            if let from = problem.pads[line.from].pin, let to = problem.pads[line.to].pin {
                result.append(RouteResult.Connection(net: problem.nets[Int(net)].id, from: from, to: to))
            }
            added = next
        }
    }
    return result
}

/// Track and via identifiers that are the same every time the same design is
/// routed, and differ between designs.
struct IdentifierSource {
    private var hash = StableHash()
    private var counter: UInt64 = 0

    init(design: Design) {
        for part in design.parts { hash.combine(part.id.rawValue) }
        for track in design.tracks { hash.combine(track.id.rawValue) }
        for via in design.vias { hash.combine(via.id.rawValue) }
        for net in design.nets { hash.combine(net.id.rawValue) }
        hash.combine(UInt64(design.tracks.count))
    }

    mutating func next<Subject>() -> PCBCore.ID<Subject> {
        counter += 1
        var first = hash
        first.combine(counter)
        var second = first
        second.combine(0x5bd1_e995)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8(truncatingIfNeeded: first.value >> (8 * UInt64(i)))
            bytes[8 + i] = UInt8(truncatingIfNeeded: second.value >> (8 * UInt64(i)))
        }
        // Mark it a version 4, RFC 4122 variant UUID.
        bytes[6] = (bytes[6] & 0x0f) | 0x40
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return PCBCore.ID(uuid)
    }
}
