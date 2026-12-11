import Foundation
import Synchronization

/// How hard routing works. iOS lets an app in the background use about half
/// a processor, averaged over a few minutes, and ends its work if it takes
/// more; routing alone takes most of one. While gentle, routing rests
/// longer than it works, using well under half a processor (about a third)
/// at about a third of the speed.
public enum RoutingPace {
    private static let gentle = Atomic<Bool>(false)
    /// When the current stretch of work began, in nanoseconds of uptime.
    private static let stretchStart = Atomic<UInt64>(0)

    public static var isGentle: Bool {
        gentle.load(ordering: .relaxed)
    }

    public static func setGentle(_ on: Bool) {
        stretchStart.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
        gentle.store(on, ordering: .relaxed)
    }

    /// Called often while routing: while gentle, once a few milliseconds of
    /// work have gone by, rests for longer than they took.
    @inline(__always)
    static func breathe() {
        guard gentle.load(ordering: .relaxed) else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let worked = now &- stretchStart.load(ordering: .relaxed)
        guard worked > 4_000_000 else { return }
        Thread.sleep(forTimeInterval: min(0.05, Double(worked) * 1.6 / 1e9))
        stretchStart.store(DispatchTime.now().uptimeNanoseconds, ordering: .relaxed)
    }
}
