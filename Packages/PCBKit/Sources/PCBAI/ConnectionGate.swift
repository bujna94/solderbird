import Synchronization

/// Holds a retry until a connection can work. On iPhone, iOS cuts an app's
/// connections once it has been in the background a while and then
/// freezes it: a request that failed that way is tried again when the app
/// is back on screen, not given up on after a few quick tries made while
/// away.
public enum ConnectionGate {
    private static let wait = Mutex<(@Sendable () async -> Bool)?>(nil)

    /// `wait` returns once a connection can work again, true if it had to
    /// wait for that.
    public static func set(_ wait: (@Sendable () async -> Bool)?) {
        self.wait.withLock { $0 = wait }
    }

    /// True if it waited: the try that failed while away isn't counted.
    static func waitUntilUsable() async -> Bool {
        guard let wait = wait.withLock({ $0 }) else { return false }
        return await wait()
    }
}
