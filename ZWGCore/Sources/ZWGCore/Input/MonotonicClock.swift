import Foundation

/// One monotonic clock for everything the gesture engine measures.
///
/// **Unit trap.** `CGEvent.timestamp` is in **mach absolute time ticks**, not seconds: on this
/// machine the timebase is `125/3`, i.e. one tick is ≈ 41.67 ns, so subtracting a raw
/// `CGEvent.timestamp` from `ProcessInfo.systemUptime` is off by that factor — which is how the
/// start-drag timeout once ended up scheduled roughly two weeks into the future.
///
/// Pointer events are therefore stamped with this clock **as they are delivered**
/// (`PointerEvent.timestamp`), and every duration the engine computes compares like with like.
/// The event's *own* timestamp — how old the event already was when it reached us — is carried
/// separately as `PointerEvent.sourceTimestamp` and converted with `seconds(machTimestamp:)`.
/// After conversion the two are on the same base; the caller still sanity-checks it, because the
/// unit of `CGEvent.timestamp` can only be confirmed against a real event (see
/// `isPlausible(_:now:)` and the self-check in `InputCoordinator`).
public enum MonotonicClock {
    /// Seconds since boot. Monotonic, unaffected by wall-clock adjustments.
    public static var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// How many nanoseconds one mach tick is worth: `125/3` ≈ 41.67 on Apple Silicon, `1` on Intel.
    public static let nanosecondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return 1 }
        return Double(info.numer) / Double(info.denom)
    }()

    /// Converts a mach absolute time timestamp (what `CGEvent.timestamp` carries) into the same
    /// seconds-since-boot base as `now`.
    public static func seconds(machTimestamp: UInt64) -> TimeInterval {
        Double(machTimestamp) * nanosecondsPerTick / 1_000_000_000
    }

    /// Whether a converted event timestamp is close enough to `now` to be believed.
    ///
    /// Exists because the unit of `CGEvent.timestamp` cannot be settled from documentation alone
    /// on every macOS release: a wrong conversion is off by the timebase ratio (≈ 41.67×) and
    /// lands far in the future or far in the past. Anything outside this window is reported as
    /// "no event time available" instead of being fed to the engine's diagnostics.
    public static func isPlausible(_ seconds: TimeInterval, now: TimeInterval = MonotonicClock.now) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return false }
        return abs(now - seconds) <= 5
    }
}
