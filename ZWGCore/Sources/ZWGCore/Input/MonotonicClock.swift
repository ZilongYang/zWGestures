import Foundation

/// One monotonic clock for everything the gesture engine measures.
///
/// **Unit trap, measured the hard way (2026-10-18).** `CGEvent.timestamp` is *not* a duration in
/// seconds and it is *not* mach ticks either: on this machine it is **nanoseconds since boot**.
/// The tap's first real event stamped `957959553683916`, which is `957959.5537 s` — within 2 ms of
/// `ProcessInfo.systemUptime` (`957959.5551 s`). Interpreting the same number as mach ticks (the
/// guess this file used to make) is 41.67× too large and lands 1.26 years in the past.
///
/// Subtracting a raw `CGEvent.timestamp` from `systemUptime` is therefore off by 1e9 — the same
/// class of mistake that once scheduled the start-drag timeout roughly two weeks into the future.
///
/// Pointer events are stamped with this clock **as they are delivered** (`PointerEvent.timestamp`),
/// and every duration the engine computes compares like with like. The event's *own* timestamp —
/// how old it already was when it reached us — is carried separately as
/// `PointerEvent.sourceTimestamp`, converted with `seconds(fromEventTimestamp:)`. Because the unit
/// depends on the OS, `InputCoordinator` still verifies it once against a real event
/// (`isPlausible(_:now:)`) and drops the value instead of feeding garbage to the diagnostics.
public enum MonotonicClock {
    /// Seconds since boot. Monotonic, unaffected by wall-clock adjustments.
    public static var now: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    /// How many nanoseconds one mach tick is worth: `125/3` ≈ 41.67 on Apple Silicon, `1` on Intel.
    ///
    /// Only needed by the fallback in `seconds(fromEventTimestamp:)`.
    public static let nanosecondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return 1 }
        return Double(info.numer) / Double(info.denom)
    }()

    /// Which unit a `CGEvent` timestamp turned out to be in, once converted and checked.
    public enum EventTimestampUnit: Sendable, Equatable {
        /// `raw / 1e9` — what this machine actually delivers (measured 2026-10-18).
        case nanoseconds
        /// `raw × timebase / 1e9` — the fallback for a system that hands out mach ticks.
        case machTicks
        /// Neither reading lands next to `now`: the value must not be used.
        case unrecognised
    }

    /// Works out which unit an event timestamp is in by checking both readings against `now`.
    ///
    /// Two candidates only, and they are 41.67× apart on Apple Silicon, so the choice is
    /// unambiguous whenever either one lands within seconds of the current clock.
    public static func eventTimestampUnit(
        _ raw: UInt64,
        now: TimeInterval = MonotonicClock.now
    ) -> EventTimestampUnit {
        if isPlausible(readAsNanoseconds(raw), now: now) { return .nanoseconds }
        if isPlausible(readAsTicks(raw), now: now) { return .machTicks }
        return .unrecognised
    }

    /// Converts a `CGEvent` timestamp into the same seconds-since-boot base as `now`.
    ///
    /// Callers must check `isPlausible` (or `eventTimestampUnit`) before using the result: when the
    /// unit is unrecognised this returns the nanosecond reading, which is meant to be dropped.
    public static func seconds(fromEventTimestamp raw: UInt64) -> TimeInterval {
        switch eventTimestampUnit(raw) {
        case .nanoseconds, .unrecognised: readAsNanoseconds(raw)
        case .machTicks: readAsTicks(raw)
        }
    }

    /// `raw` read as seconds since boot, assuming nanoseconds.
    public static func readAsNanoseconds(_ raw: UInt64) -> TimeInterval {
        Double(raw) / 1_000_000_000
    }

    /// `raw` read as seconds since boot, assuming mach absolute time ticks.
    public static func readAsTicks(_ raw: UInt64) -> TimeInterval {
        Double(raw) * nanosecondsPerTick / 1_000_000_000
    }

    /// Whether a converted event timestamp is close enough to `now` to be believed.
    ///
    /// A wrong unit is off by the timebase ratio (≈ 41.67×) and lands far in the future or far in
    /// the past, so a generous window is enough to tell the two apart. Anything outside it is
    /// reported as "no event time available" instead of being fed to the engine's diagnostics.
    public static func isPlausible(_ seconds: TimeInterval, now: TimeInterval = MonotonicClock.now) -> Bool {
        guard seconds.isFinite, seconds > 0 else { return false }
        return abs(now - seconds) <= 5
    }
}
