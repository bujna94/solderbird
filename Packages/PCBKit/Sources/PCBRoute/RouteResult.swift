import PCBCore

/// What the autorouter produced: copper to add, and what it couldn't route.
public struct RouteResult: Sendable {
    /// A connection still missing after routing: two pins of `net` that no
    /// copper joins, the same pairs the ratsnest shows.
    public struct Connection: Hashable, Sendable {
        public var net: ID<Net>
        public var from: PinReference
        public var to: PinReference

        public init(net: ID<Net>, from: PinReference, to: PinReference) {
            self.net = net
            self.from = from
            self.to = to
        }
    }

    public struct Statistics: Hashable, Sendable {
        /// Rip-up-and-reroute rounds, over every pass.
        public var iterations: Int
        /// Connections the router set out to make.
        public var connections: Int
        public var routedConnections: Int
        public var duration: Duration
        public var gridPitch: Length
        public var trackLength: Length
        public var viaCount: Int
    }

    /// New tracks, each marked `origin: .ai`.
    public var tracks: [Track]
    /// New through vias, each marked `origin: .ai`.
    public var vias: [Via]
    public var unrouted: [Connection]
    public var statistics: Statistics
    /// The task was cancelled; the result holds no copper.
    public var isCancelled: Bool
    /// The board is too large for the router's grid (see
    /// `Autorouter.maximumGridNodes`); nothing was routed.
    public var isBoardTooLarge = false
    /// Nets every connection of which the router made, before pours were
    /// refilled around the new copper.
    var netsFullyRouted: Set<ID<Net>> = []

    /// Adds the copper to a design as one undoable step.
    public var edit: DesignEdit {
        DesignEdit.addCopper(tracks: tracks, vias: vias, name: "Autoroute")
    }

    static func cancelled(connections: Int) -> RouteResult {
        RouteResult(
            tracks: [],
            vias: [],
            unrouted: [],
            statistics: Statistics(iterations: 0, connections: connections, routedConnections: 0, duration: .zero, gridPitch: .zero, trackLength: .zero, viaCount: 0),
            isCancelled: true
        )
    }
}
