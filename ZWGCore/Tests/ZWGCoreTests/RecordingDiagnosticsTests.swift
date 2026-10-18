import CoreGraphics
import Foundation
import Testing

@testable import ZWGCore

/// 录制诊断（docs/PLAN-2026-10-18.md §3）：这一层的代码本身不参与识别，但它是
/// 「这一笔为什么没识别」唯一可以量出来的依据，所以钉住它的语义。
private let t0: TimeInterval = 1000

private func event(
    _ kind: PointerEvent.Kind,
    _ x: CGFloat,
    _ y: CGFloat,
    at t: TimeInterval,
    source: TimeInterval? = nil
) -> PointerEvent {
    PointerEvent(
        kind: kind,
        location: CGPoint(x: x, y: y),
        timestamp: t,
        sourceTimestamp: source
    )
}

@Suite("录制诊断")
struct RecordingDiagnosticsTests {
    @Test("事件时间戳按纳秒换算（真机实测的单位）；mach tick 走兜底分支；离谱的值被拒绝")
    func eventTimestampConversionMatchesOurClock() {
        let now = MonotonicClock.now

        // 真机实测的单位：`CGEvent.timestamp` 是「自启动以来的纳秒」。
        let asNanoseconds = UInt64(now * 1_000_000_000)
        let converted = MonotonicClock.seconds(fromEventTimestamp: asNanoseconds)
        #expect(abs(converted - now) < 0.01, "换算后 \(converted) 与当前时钟 \(now) 应该几乎相等")
        #expect(MonotonicClock.isPlausible(converted, now: now))

        // 万一某个系统给的是 mach tick：兜底分支也要落回同一量级，而不是差 41.67 倍。
        let fromTicks = MonotonicClock.seconds(fromEventTimestamp: mach_absolute_time())
        #expect(MonotonicClock.isPlausible(fromTicks, now: now), "mach tick 兜底也应同基")

        // 两种单位都不是的数值必须被拒绝，而不是喂给引擎。
        #expect(!MonotonicClock.isPlausible(0, now: now))
        #expect(!MonotonicClock.isPlausible(Double(asNanoseconds) * 41.67, now: now))
    }

    @Test("引擎统计交付数、收点数、丢弃原因、最长空档、到达延迟与轨迹尖端年龄")
    func engineRecordsWhatTheSamplingGateDid() {
        let engine = InputEngine(settings: EngineSettings())

        _ = engine.handle(event(.down(.right), 100, 100, at: t0))
        _ = engine.handle(event(.drag(.right), 100, 88, at: t0 + 0.016, source: t0 + 0.013))
        // 距离够但来得太早：被抽稀闸门丢掉（这正是「按到达时间抽稀」的后果）。
        _ = engine.handle(event(.drag(.right), 100, 80, at: t0 + 0.017, source: t0 + 0.014))
        // 距离与间隔都够：收下，最长空档从上一点 88 算到 70。
        _ = engine.handle(event(.drag(.right), 100, 70, at: t0 + 0.030, source: t0 + 0.027))
        // 离上一个收下的点只有 0.5pt：太近。
        _ = engine.handle(event(.drag(.right), 100, 69.5, at: t0 + 0.045, source: t0 + 0.042))
        let decision = engine.handle(event(.up(.right), 100, 70, at: t0 + 0.050, source: t0 + 0.047))

        guard case .gestureCompleted(let candidate) = decision.effect else {
            Issue.record("应产出 gestureCompleted，实际为 \(decision.effect)")
            return
        }
        let diagnostics = candidate.diagnostics
        #expect(candidate.stroke.points.count == 3, "起笔点 + 两个收下的采样")
        #expect(diagnostics.deliveredDragEvents == 4, "交付了 4 个 drag 事件")
        #expect(diagnostics.keptSamples == 3, "收点数与轨迹点数一致（含起笔点）")
        #expect(diagnostics.rejectedTooSoon == 1, "只有「来得太早」那一个")
        #expect(diagnostics.rejectedTooClose == 1, "只有「太近」那一个")
        #expect(abs(diagnostics.longestGap - 18) < 0.001, "最长空档 88 → 70 是 18pt")
        #expect(abs(diagnostics.maxArrivalDelay - 0.003) < 0.0001, "最大的到达延迟是 3ms")
        #expect(abs(diagnostics.maxSampleAge - 0.016) < 0.0001, "轨迹尖端最旧 16ms（按下 → 第一个被收下的采样点）")
    }

    @Test("没有事件自身时间戳时，到达延迟保持 0，不影响其它统计")
    func missingSourceTimestampIsHarmless() {
        let engine = InputEngine(settings: EngineSettings())
        _ = engine.handle(event(.down(.right), 100, 100, at: t0))
        _ = engine.handle(event(.drag(.right), 100, 80, at: t0 + 0.020))
        let decision = engine.handle(event(.up(.right), 100, 80, at: t0 + 0.030))

        guard case .gestureCompleted(let candidate) = decision.effect else {
            Issue.record("应产出 gestureCompleted，实际为 \(decision.effect)")
            return
        }
        #expect(candidate.diagnostics.maxArrivalDelay == 0)
        #expect(candidate.diagnostics.deliveredDragEvents == 1)
        #expect(candidate.diagnostics.longestGap == 20)
    }

    @Test("结构摘要给出一眼能读的角度与占比")
    func structureSummaryIsReadable() {
        // 屏幕坐标：先向下 200pt，再向右 200pt。
        let structure = StrokeStructure.make(from: [
            CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 200), CGPoint(x: 200, y: 200),
        ])
        #expect(structure?.summary() == "(90°,0.50) (0°,0.50)")
    }
}
