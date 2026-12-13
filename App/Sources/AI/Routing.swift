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
        let job = beginJob()
        startTask = Task { [weak self] in
            let first = await Routing.reroute(design, nets: broken.nets, progress: progress)
            if !first.cancelled, !first.tooLarge, first.unrouted > 0 { self?.aiActivity = AIActivity(title: "Routing the whole board again…") }
            let harder = first.cancelled || first.tooLarge
                ? (design: first.design, unrouted: first.unrouted, cancelled: first.cancelled, wholeBoard: false)
                : await Routing.finish(first.design, unrouted: first.unrouted, progress: progress)
            let result = (design: harder.design, unrouted: harder.unrouted, cancelled: harder.cancelled, tooLarge: first.tooLarge)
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
                routingLeft("Re-routed what it could, then the whole board; \(Self.connections(result.unrouted)) still couldn't be routed: \(Routing.unroutedConnections(result.design)). \(Self.boxedInAdvice)")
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
        let job = beginJob()
        startTask = Task { [weak self] in
            let first = await Routing.route(design, progress: progress)
            if !first.cancelled, !first.tooLarge, first.unrouted > 0 { self?.aiActivity = AIActivity(title: "Routing the whole board again…") }
            let harder = first.cancelled || first.tooLarge
                ? (design: first.design, unrouted: first.unrouted, cancelled: first.cancelled, wholeBoard: false)
                : await Routing.finish(first.design, unrouted: first.unrouted, progress: progress)
            let (routed, unrouted, cancelled, tooLarge, wholeBoard) = (harder.design, harder.unrouted, harder.cancelled, first.tooLarge, harder.wholeBoard)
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
                    routingLeft("The router tried connection by connection, then the whole board again, and found no room for \(Self.connections(unrouted)): \(Routing.unroutedConnections(design)). \(Self.boxedInAdvice)")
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
                routingLeft("Routed most connections, then tried the whole board again; \(Self.connections(unrouted)) still couldn't be routed: \(Routing.unroutedConnections(routed)). \(Self.boxedInAdvice)")
            }
        }
    }

    static var boxedInAdvice: String {
        "Other parts or tracks box them in. Move the parts at their ends apart a little, or ask \(AISettings.shared.assistantName) to make room, then Route again. Four copper layers (Copper layers, in the board's settings) also give the router room."
    }

    static func connections(_ count: Int) -> String {
        count == 1 ? "1 connection" : "\(count) connections"
    }

    /// What routing couldn't do: kept in the conversation, so it's there to
    /// read even if the app wasn't on screen when routing ended, and shown.
    private func routingLeft(_ text: String) {
        say(.problem, text)
        guard !showsConversation else { return }
        if repliesAsBadge { unreadReplies += 1 }
        show(text)
    }
}
