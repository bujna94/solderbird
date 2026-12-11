#if os(iOS)
import BackgroundTasks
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

    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var events = 0
    private var lastSubtitle = Date.distantPast
    /// Stops the work when iOS ends the task early.
    private var onExpire: (() -> Void)?

    /// A job began, with the app on screen.
    func begin(title: String, onExpire: @escaping () -> Void) {
        finish()
        self.onExpire = onExpire
        events = 0
        askForNotifications()
        guard let bundle = Bundle.main.bundleIdentifier else { return }
        let id = "\(bundle).ai.\(UUID().uuidString.prefix(8))"
        identifier = id
        guard BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main, launchHandler: Self.handler(for: id)) else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: "\(AISettings.shared.assistantName) is working")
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
        task.progress.totalUnitCount = 100
        task.progress.completedUnitCount = 2
        task.expirationHandler = Self.expiry(for: id)
        self.task = task
    }

    private func expired(id: String) {
        guard identifier == id else { return }
        let stop = onExpire
        finish(success: false)
        stop?()
        notify(title: "\(AISettings.shared.assistantName) stopped", body: "iOS ended the work while Solderbird was in the background. Your request is back in the bar: send it again.")
    }

    /// Something happened: the task shows it's alive, or iOS takes it for
    /// stalled and ends it.
    func progressed(_ detail: String) {
        guard let task else { return }
        events += 1
        // Creeps toward the end; how long a run takes isn't known.
        task.progress.completedUnitCount = Int64(95 - 93 * pow(0.997, Double(events)))
        if Date.now.timeIntervalSince(lastSubtitle) > 1, !detail.isEmpty {
            lastSubtitle = .now
            task.updateTitle(task.title, subtitle: String(detail.suffix(80)))
        }
    }

    /// The run under way, to name when it ends.
    var current: String? { identifier }

    /// The job ended; `outcome` is what was said last, to tell the user if
    /// they're elsewhere. Nothing if another run began since.
    func ended(_ outcome: ConversationEntry?, run: String?) {
        guard let run, identifier == run else { return }
        let failed = outcome?.role == .problem
        if UIApplication.shared.applicationState != .active, let outcome, outcome.role != .user {
            notify(title: failed ? "\(AISettings.shared.assistantName) hit a problem" : "Your board is ready", body: outcome.text)
        }
        finish(success: !failed)
    }

    private func finish(success: Bool = true) {
        if let task {
            task.progress.completedUnitCount = 100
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
