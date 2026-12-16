import Foundation
import PCBAI
import PCBCore
import PCBRules

extension EditorModel {
    /// Mends what moving parts broke, as one undoable step: the broken track
    /// pieces of those nets go and just those nets are routed again; every
    /// other track stays. With nothing left to connect, the pieces only go.
    func repair(_ broken: BrokenConnections) {
        guard aiActivity == nil, !broken.nets.isEmpty else { return }
        guard broken.connections > 0 else {
            perform(.removeDeadCopper(on: broken.nets))
            return
        }
        let design = design
        tool = .select
        aiActivity = AIActivity(title: "Re-routing…")
        let progress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }
        fourLayerOffer = nil
        let job = beginJob()
        startTask = Task { [weak self] in
            let first = await Routing.reroute(design, nets: broken.nets, progress: progress)
            if !first.cancelled, !first.tooLarge, first.unrouted > 0 { self?.aiActivity = AIActivity(title: Self.wholeBoardTitle) }
            let harder = first.cancelled || first.tooLarge
                ? (design: first.design, unrouted: first.unrouted, cancelled: first.cancelled, wholeBoard: false)
                : await Routing.finish(first.design, unrouted: first.unrouted, progress: progress)
            let result = (design: harder.design, unrouted: harder.unrouted, cancelled: harder.cancelled, tooLarge: first.tooLarge)
            let four = result.cancelled || result.tooLarge ? nil : await self?.fourLayers(result.design, unrouted: result.unrouted, progress: progress)
            guard let self, isCurrent(job) else { return }
            aiActivity = nil
            guard !result.cancelled else { return }
            guard !result.tooLarge else {
                show(Routing.tooLargeMessage)
                return
            }
            // Routed from the board as it was: applying it would undo edits
            // made meanwhile.
            guard self.design == design else {
                show("The board changed while re-routing, so nothing was changed. Try again.")
                return
            }
            guard result.design != design, perform(DesignEdit(name: "Re-route") { $0 = result.design }) else { return }
            if result.unrouted == 0 {
                show("Re-routed the broken connections.")
            } else {
                routingLeft("Re-routed what it could, then the whole board; \(Self.connections(result.unrouted)) still couldn't be routed: \(Routing.unroutedConnections(result.design)). \(Self.advice(four))", offering: four)
            }
        }
    }

    /// Routes again the copper that shorts or comes too close to another
    /// net, as one undoable step: the router makes room in seconds, where
    /// the assistant doesn't see the copper and can only guess.
    func rerouteCrowdedCopper() {
        guard aiActivity == nil else { return }
        let design = design
        tool = .select
        aiActivity = AIActivity(title: RepairPill.busyTitle)
        let progress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }
        fourLayerOffer = nil
        let job = beginJob()
        startTask = Task { [weak self] in
            let result = await Routing.rerouteCrowded(design, progress: progress)
            guard let self, isCurrent(job) else { return }
            aiActivity = nil
            guard !result.cancelled else { return }
            guard let routed = result.design else {
                show("Routing again didn't find a clearer way. Move the part a little, then Route.")
                return
            }
            guard self.design == design else {
                show("The board changed while re-routing, so nothing was changed. Try again.")
                return
            }
            guard perform(DesignEdit(name: "Re-route Crowded Tracks") { $0 = routed }) else { return }
            if result.unrouted > 0 {
                routingLeft("Routed the crowded tracks again; \(Self.connections(result.unrouted)) still couldn't be routed: \(Routing.unroutedConnections(routed)). \(Self.advice(nil))")
            } else {
                show(result.left == 0 ? "Routed the crowded tracks again, clear of the other nets." : "Routed the crowded tracks again; \(result.left) still \(result.left == 1 ? "is" : "are") too close.")
            }
        }
    }

    static let autorouteTitle = "Routing…"

    /// Routes everything that isn't routed yet, as one undoable step.
    func autoroute() {
        guard aiActivity == nil, !design.nets.isEmpty else { return }
        let design = design
        tool = .select
        aiActivity = AIActivity(title: Self.autorouteTitle)
        let progress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.aiActivity?.detail = text }
        }
        fourLayerOffer = nil
        let job = beginJob()
        startTask = Task { [weak self] in
            let first = await Routing.route(design, progress: progress)
            if !first.cancelled, !first.tooLarge, first.unrouted > 0 { self?.aiActivity = AIActivity(title: Self.wholeBoardTitle) }
            let harder = first.cancelled || first.tooLarge
                ? (design: first.design, unrouted: first.unrouted, cancelled: first.cancelled, wholeBoard: false)
                : await Routing.finish(first.design, unrouted: first.unrouted, progress: progress)
            let (routed, unrouted, cancelled, tooLarge, wholeBoard) = (harder.design, harder.unrouted, harder.cancelled, first.tooLarge, harder.wholeBoard)
            let four = cancelled || tooLarge ? nil : await self?.fourLayers(routed, unrouted: unrouted, progress: progress)
            guard let self, isCurrent(job) else { return }
            aiActivity = nil
            guard !cancelled else { return }
            guard !tooLarge else {
                show(Routing.tooLargeMessage)
                return
            }
            let added = routed.tracks.count - design.tracks.count
            guard routed != design else {
                if unrouted == 0 {
                    show("Everything is already routed.")
                } else {
                    routingLeft("The router tried connection by connection, then the whole board again, and found no room for \(Self.connections(unrouted)): \(Routing.unroutedConnections(design)). \(Self.advice(four))", offering: four)
                }
                return
            }
            // Routed from the board as it was: applying it would undo edits
            // made meanwhile.
            guard self.design == design else {
                show("The board changed during routing, so the new tracks weren't added. Choose Autoroute again.")
                return
            }
            guard perform(DesignEdit(name: "Autoroute") { $0 = routed }) else { return }
            if unrouted == 0 {
                show(wholeBoard
                    ? "Routed everything. The last connections were boxed in, so the whole board was routed again."
                    : "Routed everything with \(added) track segments and \(routed.vias.count - design.vias.count) vias.")
            } else {
                routingLeft("Routed most connections, then tried the whole board again; \(Self.connections(unrouted)) still couldn't be routed: \(Routing.unroutedConnections(routed)). \(Self.advice(four))", offering: four)
            }
        }
    }

    static let wholeBoardTitle = "Routing the whole board again…"
    static let fourLayersTitle = "Trying four copper layers…"

    /// What to do about connections routing left. Four layers are offered
    /// when they were tried and route everything.
    static func advice(_ fourLayers: Design?) -> String {
        let room = "move the parts at their ends apart a little, or ask \(AISettings.shared.assistantName) to make room, then Route again."
        guard fourLayers != nil else { return "Other parts or tracks box them in: " + room }
        return "On four copper layers, with a ground plane inside, everything routes; four-layer boards cost more to make. Or " + room
    }

    /// When routing left connections on a board with fewer than four
    /// copper layers: the board routed on four, if that makes them all.
    private func fourLayers(_ routed: Design, unrouted: Int, progress: @escaping @Sendable (String) -> Void) async -> Design? {
        guard unrouted > 0, routed.board.stackup.copperLayerCount < 4 else { return nil }
        aiActivity = AIActivity(title: Self.fourLayersTitle)
        return await Routing.onFourLayers(routed, progress: progress).design
    }

    /// Switches to the four-layer board routing offered, as one undoable
    /// step, if the board hasn't changed since.
    func useFourLayers() {
        guard let offer = fourLayerOffer else { return }
        fourLayerOffer = nil
        guard design == offer.base else {
            show("The board changed since, so it wasn't switched. Route again to try four layers.")
            return
        }
        guard perform(DesignEdit(name: "Use Four Copper Layers") { $0 = offer.routed }) else { return }
        show("The board has four copper layers now, and everything is routed.")
    }

    static func connections(_ count: Int) -> String {
        count == 1 ? "1 connection" : "\(count) connections"
    }

    /// What routing couldn't do: kept in the conversation, so it's there to
    /// read even if the app wasn't on screen when routing ended, and shown.
    private func routingLeft(_ text: String, offering fourLayers: Design? = nil) {
        say(.problem, text)
        if let fourLayers, let entry = conversation.last {
            fourLayerOffer = FourLayerOffer(entry: entry.id, base: design, routed: fourLayers)
        }
        guard !showsConversation else { return }
        if repliesAsBadge { unreadReplies += 1 }
        show(text)
    }
}

/// Four copper layers, offered under the message about what two left.
struct FourLayerOffer {
    /// The conversation entry the offer shows under.
    let entry: UUID
    /// The board it was routed from; the offer stands while it's unchanged.
    let base: Design
    let routed: Design
}
