import Foundation
import PCBCore
import Testing
@testable import PCBRoute

/// Gentle routing, for an app in the background on iPhone, stays under
/// iOS's limit of about half a processor and routes the same.
@Suite(.serialized)
struct RoutingPaceTests {
    /// This thread's processor time: routing runs on it, other tests don't.
    static func processorSeconds() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9
    }

    @Test func gentleRoutingUsesAboutHalfAProcessor() async {
        let design = PerformanceBoard.make()
        let normal = Autorouter().routeSynchronously(design, nets: nil, progress: nil)

        RoutingPace.setGentle(true)
        defer { RoutingPace.setGentle(false) }
        let clock = ContinuousClock.now, cpu = Self.processorSeconds()
        let gentle = Autorouter().routeSynchronously(design, nets: nil, progress: nil)
        let wall = ContinuousClock.now - clock
        let used = Self.processorSeconds() - cpu
        let seconds = Double(wall.components.seconds) + Double(wall.components.attoseconds) / 1e18
        print("PACE wall \(seconds) s, cpu \(used) s, \(Int(used / seconds * 100))%")
        #expect(used / seconds < 0.5, "\(used) s of processor in \(seconds) s")
        #expect(gentle.unrouted.count == normal.unrouted.count)
    }
}
