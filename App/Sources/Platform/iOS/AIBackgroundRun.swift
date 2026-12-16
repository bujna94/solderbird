#if os(iOS)
import BackgroundTasks
import PCBAI
import PCBCore
import UIKit
import UserNotifications

/// Keeps Claude working when the user leaves the app or the phone locks.
/// iOS suspends an app soon after it's left, which cuts off a request
/// that takes minutes; a continued-processing task keeps it running, with
/// its progress on the Lock Screen, and a notification says when it's done.
@MainActor
final class AIBackgroundRun {
    static let shared = AIBackgroundRun()

    private init() {
        Self.holdRetriesWhileAway()
    }

    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var startedAt = Date.now
    /// Moves the progress on every second: a request can think for a long
    /// while with nothing new to show, and iOS ends a task that looks
    /// stalled.
    private var ticker: Task<Void, Never>?
    /// What became of a job when iOS ended its time in the background.
    enum Expiry {
        /// Frozen as it is: it carries on when the app is back on screen.
        case paused
        /// The wiring is kept; routing starts again on return.
        case routesWhenBack
        /// Stopped, the request back in the bar.
        case lost
    }

    /// Settles the work when iOS ends the task early.
    private var onExpire: (() -> Expiry)?

    /// A job began, or carries on, with the app on screen.
    func begin(title: String, onExpire: @escaping () -> Expiry) {
        finish()
        self.onExpire = onExpire
        startedAt = .now
        askForNotifications()
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        let id = "\(bundle).ai.\(UUID().uuidString.prefix(8))"
        identifier = id
        guard BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main, launchHandler: Self.handler(for: id)) else { return }
        let (line, below) = Self.banner(title)
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: line, subtitle: below)
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            identifier = nil
        }
    }

    /// Made outside the main actor: iOS calls it from its own code.
    private nonisolated static func handler(for id: String) -> (BGTask) -> Void {
        { task in
            // Called on the main queue, as registered.
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { AIBackgroundRun.shared.started(task, id: id) }
        }
    }

    /// iOS calls it from a queue of its own: made outside the main actor,
    /// it doesn't trap there.
    private nonisolated static func expiry(for id: String) -> () -> Void {
        { Task { @MainActor in AIBackgroundRun.shared.expired(id: id) } }
    }

    private func started(_ task: BGTask, id: String) {
        guard let task = task as? BGContinuedProcessingTask, identifier == id else {
            task.setTaskCompleted(success: true)
            return
        }
        task.progress.totalUnitCount = Self.total
        task.progress.completedUnitCount = Self.progress(after: 0, from: 0)
        task.expirationHandler = Self.expiry(for: id)
        self.task = task
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
    }

    private func tick() {
        guard let task else { return }
        task.progress.completedUnitCount = Self.progress(after: Date.now.timeIntervalSince(startedAt), from: task.progress.completedUnitCount)
    }

    static let total: Int64 = 100_000

    /// How long a run takes isn't known: it creeps toward the end, about
    /// halfway at two minutes, and never stands still. A request with a
    /// re-route and a double-check can take a quarter of an hour, and a
    /// curve alone flattens out by then: progress that stopped moving for
    /// seconds at a time made iOS end the task as stalled.
    static func progress(after elapsed: TimeInterval, from current: Int64) -> Int64 {
        let curve = Int64(95_000 - 94_000 * exp(-max(elapsed, 0) / 170))
        return min(total - 1, max(curve, current + 1))
    }

    private func expired(id: String) {
        guard identifier == id else { return }
        let stop = onExpire
        let onScreen = UIApplication.shared.applicationState == .active
        let outcome = onScreen ? nil : stop?() ?? .paused
        // Paused isn't failed: marked failed, its "Task failed" stays on the
        // Lock Screen beside the run that carries the work on. Only a job
        // that was lost failed; the notification says what happened.
        finish(success: outcome != .lost)
        // On screen, the app runs anyway: only the background time is gone.
        guard let outcome else { return }
        let assistant = AISettings.shared.assistantName
        switch outcome {
        case .paused:
            notify(title: "\(assistant) is paused", body: "iOS paused Solderbird in the background. Open it and \(assistant) carries on where it left off.")
        case .routesWhenBack:
            notify(title: "Routing is paused", body: "iOS paused Solderbird in the background. The circuit is wired and kept: routing finishes when you open Solderbird.")
        case .lost:
            notify(title: "\(assistant) stopped", body: "iOS ended the work while Solderbird was in the background. Your request is back in the bar: send it again.")
        }
    }

    /// In the background with no time left there, the app is about to be
    /// frozen and can't connect.
    private var isFrozenAway: Bool {
        task == nil && UIApplication.shared.applicationState == .background
    }

    /// Holds a failed request's retry until the app is back on screen,
    /// where iOS lets it connect again. With time in the background it
    /// can connect, and tries again as usual.
    private static func holdRetriesWhileAway() {
        ConnectionGate.set {
            var waited = false
            while !Task.isCancelled, await MainActor.run(body: { AIBackgroundRun.shared.isFrozenAway }) {
                waited = true
                try? await Task.sleep(for: .seconds(1))
            }
            return waited
        }
    }

    /// The step Claude is on, as the banner's lines.
    func progressed(_ step: String) {
        guard let task, !step.isEmpty else { return }
        let (line, below) = Self.banner(step)
        guard line != task.title || below != task.subtitle else { return }
        task.updateTitle(line, subtitle: below)
    }

    /// The banner's two lines, short enough not to be cut off: the step on
    /// top ("Completing the circuit…"), which step it is below ("Step 1 of
    /// 3 · Claude is working").
    static func banner(_ title: String) -> (title: String, subtitle: String) {
        let working = "\(AISettings.shared.assistantName) is working"
        let parts = title.components(separatedBy: " · ")
        guard parts.count == 2, parts[0].hasPrefix("Step ") else { return (title, working) }
        return (parts[1], "\(parts[0]) · \(working)")
    }

    /// The run under way, to name when it ends.
    var current: String? { identifier }

    /// The job ended; `outcome` is what it said in the conversation, else
    /// `notice` what it showed, to tell the user if they're elsewhere.
    /// Every job that ends says so, routing that left connections too.
    /// Nothing if another run began since.
    func ended(_ outcome: ConversationEntry?, notice: String?, routing: Bool, run: String?) {
        guard let run, identifier == run else { return }
        let said = outcome.flatMap { $0.role == .user ? nil : $0 }
        let failed = said?.role == .problem
        if UIApplication.shared.applicationState != .active, let body = said?.text ?? notice {
            let title = routing
                ? (failed ? "Routing left connections" : "Routing finished")
                : (failed ? "\(AISettings.shared.assistantName) hit a problem" : "Your board is ready")
            notify(title: title, body: body)
        }
        finish(success: !failed)
    }

    private func finish(success: Bool = true) {
        ticker?.cancel()
        ticker = nil
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: success)
        }
        task = nil
        identifier = nil
        onExpire = nil
    }

    private func askForNotifications() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = String(body.prefix(240))
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
#endif
