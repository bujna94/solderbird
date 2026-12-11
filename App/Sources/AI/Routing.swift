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
            let result = await Routing.reroute(design, nets: broken.nets, progress: progress)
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
            show(result.unrouted == 0
                ? "Re-routed the broken connections."
                : "Re-routed what it could; \(result.unrouted) connection\(result.unrouted == 1 ? "" : "s") couldn't be routed. Try moving the part a little, or adding a layer.")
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
            let (routed, unrouted, cancelled, tooLarge) = await Routing.route(design, progress: progress)
            guard let self, isCurrent(job) else { return }
            aiActivity = nil
            guard !cancelled else { return }
            guard !tooLarge else {
                show(Routing.tooLargeMessage)
                return
            }
            let added = routed.tracks.count - design.tracks.count
            guard added > 0 || routed.vias.count != design.vias.count else {
                show(unrouted == 0 ? "Everything is already routed." : "The router couldn't find room for the remaining \(unrouted) connection\(unrouted == 1 ? "" : "s"). Try moving parts apart or adding a layer.")
                return
            }
            // Routed from the board as it was: applying it would undo edits
            // made meanwhile.
            guard self.design == design else {
                show("The board changed during routing, so the new tracks weren't added. Choose Autoroute again.")
                return
            }
            guard perform(DesignEdit(name: "Autoroute") { $0 = routed }) else { return }
            show(unrouted == 0
                ? "Routed everything with \(added) track segments and \(routed.vias.count - design.vias.count) vias."
                : "Routed most connections; \(unrouted) couldn't be routed. Try moving parts apart or adding a layer.")
        }
    }
}
