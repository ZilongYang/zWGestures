import CoreGraphics
import Foundation

/// A cheap, lock-guarded view of the engine, for the debug HUD and the menu bar.
struct InputSnapshot: Sendable, Equatable {
    var stateName: String = "idle"
    var lastEffect: String = "-"
    var strokePointCount: Int = 0
    var strokeStart: CGPoint = .zero
    var strokeEnd: CGPoint = .zero
    var eventCount: Int = 0
    var gestureCount: Int = 0
    var replayCount: Int = 0
    var timeoutCount: Int = 0
    var tapStatus: String = "stopped"
    /// Name of the last recognised gesture, or nil when the last stroke matched nothing.
    var lastGestureName: String?
    var lastGestureDistance: CGFloat?
    /// Which metric produced `lastGestureDistance`; the two scales are not comparable.
    var lastGestureMetric: StrokeMetric?
    /// Closest configured gesture when the stroke did *not* match — for diagnosing misses.
    var nearestGestureName: String?
    var nearestGestureDistance: CGFloat?
    var nearestGestureMetric: StrokeMetric?
    var strokeLength: CGFloat = 0
    var matchedCount: Int = 0
    /// Short description of the last command that actually ran.
    var lastExecuted: String?
    /// Which gesture set applied to the last stroke: the general one, or an application's.
    var targetName: String?
    /// How many times the recognition index has been rebuilt since launch. The index is expensive
    /// to build, so this number should only move when the configuration changes — **not** on every
    /// three-second application-directory refresh (docs/ROADMAP.md §21).
    var indexBuildCount: Int = 0
    /// Milliseconds between "the stroke was recognised on the tap thread" and "the command started
    /// on the main thread". This is the hand-off the user feels as an action firing late.
    var lastHandoffMilliseconds: Double = 0
    /// Largest `lastHandoffMilliseconds` seen, for spotting occasional stalls.
    var worstHandoffMilliseconds: Double = 0
}

/// Everything the tap thread needs in order to decide which gesture set applies.
///
/// The application directory is a snapshot rather than a live reference so that nothing on the
/// tap thread has to call AppKit.
struct RecognitionContext: Sendable {
    var config = WGConfig()
    var targetMode: WGTargetMode = .focused
    var applications: [Int32: WGApplicationIdentity] = [:]
    var focusedPID: Int32?

    func identity(for pid: Int32) -> WGApplicationIdentity? {
        applications[pid]
    }

    var focusedIdentity: WGApplicationIdentity? {
        focusedPID.flatMap { applications[$0] }
    }
}

/// Everything the tap thread needs, in one immutable object.
///
/// Two reasons this is a class held by reference rather than a pair of stored properties:
///
/// 1. Taking it under the lock costs a retain instead of copying the configuration and the recogniser.
/// 2. The expensive half of recognition — splitting each gesture's step lists, normalising every
///    stored trajectory, reducing every stored shape to its corner structure — is done **once here**,
///    when the configuration changes, instead of inside the tap callback. That callback is
///    synchronous and the system waits for it; doing ~8 heap allocations per gesture per event on
///    that thread is what made it slow enough to be disabled repeatedly (docs/ROADMAP.md §18).
///
/// The index is deliberately *shared* between snapshots: an application-directory refresh builds a
/// new snapshot around the same index instead of rebuilding it (see `applyConfiguration` and
/// `updateTargeting`).
final class RecognitionSnapshot: @unchecked Sendable {
    let context: RecognitionContext
    let indexes: RecognitionIndex
    let recognizer: GestureRecognizer
    /// Index builds so far, as of this snapshot — for the debug HUD.
    let indexBuildCount: Int

    init(
        context: RecognitionContext,
        recognizer: GestureRecognizer,
        indexes: RecognitionIndex,
        indexBuildCount: Int = 0
    ) {
        self.context = context
        self.recognizer = recognizer
        self.indexes = indexes
        self.indexBuildCount = indexBuildCount
    }

    /// The prepared gestures for a resolved target, or `nil` if the resolution produced a target the
    /// index does not know about (which would be a bug in `TargetResolver.effectiveTarget`).
    func index(for resolved: WGResolvedTarget) -> GestureIndex? {
        indexes.index(for: resolved)
    }
}

/// A recognised gesture together with everything the command needs to run.
struct GestureOutcome: Sendable {
    var match: RecognitionMatch
    var candidate: GestureCandidate
    var target: WGResolvedTarget
    /// Window server id of the window the gesture started over, when one was found.
    var windowID: Int?
    /// Monotonic time the tap thread finished recognising, so the main-actor hand-off can be
    /// measured instead of guessed at.
    var recognizedAt: TimeInterval
}

/// Wires the event tap to the gesture engine and carries out the engine's decisions.
///
/// `handle(_:)` and everything it calls run on the tap thread; `snapshot` may be read from
/// any thread.
final class InputCoordinator: @unchecked Sendable {
    let engine: InputEngine
    private let tap = EventTapController()

    private let snapshotLock = NSLock()
    private var snapshotStorage = InputSnapshot()

    /// Written from the main thread, read on the tap thread.
    private let recognitionLock = NSLock()
    private var recognition = RecognitionSnapshot(
        context: RecognitionContext(),
        recognizer: GestureRecognizer(),
        indexes: RecognitionIndex(config: WGConfig())
    )

    /// Builds recognition indexes off the main actor. Serial, so two configuration changes are
    /// applied in the order they happened.
    ///
    /// `indexCache` is touched **only** from this queue.
    private let buildQueue = DispatchQueue(
        label: "io.github.zilongyang.zwgestures.recognition-index",
        qos: .utility
    )
    private var indexCache = RecognitionIndexCache()

    /// Tap-thread state.
    private var pendingTimer: CFRunLoopTimer?
    private var armedPressStartedAt: TimeInterval?
    /// The target resolved when the current press began, so a stroke is matched against the
    /// application it started over even if focus changes mid-gesture.
    private var pressTarget: WGResolvedTarget?
    private var pressWindowID: Int?

    /// Published for the on-screen trail. Read from the main thread while drawing.
    private let overlayLock = NSLock()
    private var overlayStorage = OverlayState()
    private var completionCount = 0
    /// Live recognition while drawing, so the name appears before the button is released.
    private var lastPreviewAt: TimeInterval = 0
    private var previewName: String?
    private static let previewInterval: TimeInterval = 0.05

    /// Invoked on the tap thread when the tap has been taken down on purpose because its callback
    /// kept missing the system's deadline. The payload is how many timeouts were seen.
    var onTapGaveUp: (@Sendable (Int) -> Void)?

    /// Invoked on the tap thread when a stroke matches a configured gesture. The handler must
    /// return promptly — it must hand off anything slow to another queue.
    var onGestureMatched: (@Sendable (GestureOutcome) -> Void)?

    init(settings: EngineSettings = EngineSettings()) {
        engine = InputEngine(settings: settings)
    }

    var snapshot: InputSnapshot {
        snapshotLock.withLock { snapshotStorage }
    }

    var isRunning: Bool { tap.status.isRunning }

    /// The trail to draw, safe to read from the main thread.
    func overlayState() -> OverlayState {
        overlayLock.withLock { overlayStorage }
    }

    /// Publishes a **changed gesture set**: the recogniser and the index are rebuilt.
    ///
    /// The build is expensive — every stored trajectory is normalised and reduced to a structure —
    /// so it happens on `buildQueue`, never on the main actor. That path is the one a released
    /// gesture travels: the tap thread hands the match to the main actor, and main-actor work at
    /// that moment is what the user experiences as "the action fired late". This method used to run
    /// the whole build inline, on every three-second application-directory refresh, which is
    /// exactly how that latency got introduced (docs/ROADMAP.md §21).
    func applyConfiguration(
        _ context: RecognitionContext,
        settings: RecognitionSettings = RecognitionSettings()
    ) {
        let recognizer = GestureRecognizer(settings: settings)
        buildQueue.async { [weak self] in
            guard let self else { return }
            let (indexes, rebuilt) = self.indexCache.index(for: context.config, settings: settings)
            if rebuilt {
                Log.recog.notice("""
                    识别索引已重建（第 \(self.indexCache.buildCount, privacy: .public) 次，\
                    \(indexes.gestureCount, privacy: .public) 条手势）
                    """)
            }
            self.publish(RecognitionSnapshot(
                context: context,
                recognizer: recognizer,
                indexes: indexes,
                indexBuildCount: self.indexCache.buildCount
            ))
        }
    }

    /// Publishes a **changed targeting snapshot** — which applications are running, which one is
    /// frontmost — without rebuilding anything.
    ///
    /// This is the three-second path. It reuses the index that is already published, so the whole
    /// update is an allocation and a lock: nothing here can delay a gesture that just finished.
    func updateTargeting(_ context: RecognitionContext) {
        let current = recognitionLock.withLock { recognition }

        // The published index must belong to *this* configuration. Two things can break that: the
        // launch order (the application directory refreshes once before the configuration is
        // applied), and a configuration change whose build is still queued. Republishing an index
        // that does not match would look like "gestures silently stop responding", which is the
        // hardest kind of bug to find — so fall back to a real rebuild instead.
        guard current.context.config == context.config else {
            applyConfiguration(context, settings: current.recognizer.settings)
            return
        }

        publish(RecognitionSnapshot(
            context: context,
            recognizer: current.recognizer,
            indexes: current.indexes,
            indexBuildCount: current.indexBuildCount
        ))
    }

    private func publish(_ snapshot: RecognitionSnapshot) {
        recognitionLock.withLock { recognition = snapshot }
    }

    // MARK: - Lifecycle

    @discardableResult
    func start() -> Bool {
        // Set before starting: the tap thread reads them, and they never change afterwards.
        tap.handler = { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        tap.onSystemDisable = { [weak self] in
            // The tap was off for a while, so a button release may have been missed. Drop the
            // in-flight state rather than replaying a gesture that never finished.
            guard let self else { return }
            self.cancelPendingTimer()
            self.engine.reset()
            self.clearTrail()
            self.updateSnapshot(with: .suppress, state: self.engine.state)
        }
        tap.onTapThreadTeardown = { [weak self] in
            self?.cancelPendingTimer()
            self?.cancelHeartbeat()
        }
        tap.onGiveUp = { [weak self] timeoutCount in
            // The tap is already down: drop the in-flight state so nothing is replayed later, then
            // let the owner decide what to tell the user.
            guard let self else { return }
            self.cancelPendingTimer()
            self.engine.reset()
            self.clearTrail()
            self.updateSnapshot(with: .suppress, state: self.engine.state)
            self.onTapGaveUp?(timeoutCount)
        }

        let installed = tap.start()
        if installed, Diagnostics.isEnabled {
            tap.performOnTapThread { [weak self] in self?.installHeartbeat() }
        }
        if !installed {
            Log.input.error("event tap 安装失败：\(String(describing: self.tap.status), privacy: .public)")
        }
        updateSnapshot(with: .suppress, state: engine.state)
        return installed
    }

    func stop() {
        tap.stop()
    }

    // MARK: - Tap thread

    private func handle(_ event: CGEvent) -> CGEvent? {
        let callbackStart = MonotonicClock.now
        defer {
            maxCallbackDuration = max(maxCallbackDuration, MonotonicClock.now - callbackStart)
        }

        // Never react to our own synthetic events.
        guard !SyntheticEventPoster.isSynthetic(event) else { return event }

        // One-off, on a real event: see `reportTimestampSelfCheckIfNeeded`.
        reportTimestampSelfCheckIfNeeded(event)

        // `EventTapController.eventMask` deliberately contains no keyboard events: the
        // emergency-stop shortcut is watched with listen-only `NSEvent` monitors instead, so a
        // slow tap callback can never hold up typing across the whole system.
        guard let pointerEvent = Self.pointerEvent(from: event) else { return event }

        let decision = engine.handle(pointerEvent)
        recordDiagnosticTimeline(pointerEvent, state: decision.state)
        perform(decision.effect)
        updateSnapshot(with: decision.effect, state: decision.state)
        captureTargetIfNeeded(for: decision.state)
        publishTrail(state: decision.state, effect: decision.effect)
        rescheduleStartDragTimeout(for: decision.state)

        return decision.effect == .passThrough ? event : nil
    }

    private func perform(_ effect: EngineEffect) {
        switch effect {
        case .passThrough, .suppress:
            break

        case .replay(let events):
            SyntheticEventPoster.post(events)

        case .gestureCompleted(let candidate):
            handleCompletedGesture(candidate)
        }
    }

    /// A finished stroke either matches a configured gesture or is simply discarded.
    ///
    /// Restraint matters here: once a stroke has passed the drag threshold the user was drawing a
    /// gesture, so an unrecognised one must not fall through as a context-menu-triggering drag.
    /// Ordinary clicks are unaffected — those never reach this method, they are replayed by the
    /// engine's `.replay` effect when the press turns out to be a plain click.
    private func handleCompletedGesture(_ candidate: GestureCandidate) {
        let snapshot = recognitionLock.withLock { recognition }
        let resolved = pressTarget ?? resolveTarget(at: candidate.stroke.startPoint, in: snapshot.context)
        let windowID = pressWindowID
        pressTarget = nil
        pressWindowID = nil

        // One pass yields both: diagnosing a miss needs the closest configured gesture anyway
        // ("nothing matched" without a number is impossible to act on), and scoring every gesture
        // twice made the miss path — the slowest one — twice as slow as it had to be.
        let outcome = snapshot.index(for: resolved).map { index in
            snapshot.recognizer.recognizeWithNearest(
                stroke: candidate.stroke,
                button: candidate.button,
                modifiers: candidate.modifiers,
                in: index,
                triggerMatrix: resolved.triggerMatrix
            )
        }
        if outcome == nil {
            // 只可能是 TargetResolver 与 RecognitionIndex 的合并规则不一致。记下来，而不是让手势
            // 「静默不响应」—— 那种现象最难查。
            Log.recog.error("目标不在识别索引里，本次未识别：\(resolved.displayName, privacy: .public)")
        }
        let match = outcome?.match
        let nearest = outcome?.nearest

        strokeNumber += 1
        let number = strokeNumber
        // 松手前的实时预览名。用户看到的绿色名字就是它；最终判定可能不同（预览只是半截笔画的结论），
        // 「识别了却没有动作」首先要分辨的就是这两者（2026-10-19 报告）。
        let previewAtRelease = previewName

        // 这一笔有没有真的丢地（有距离没记到）。只有丢了才值得把时间线落盘。
        let lostGround = Diagnostics.isEnabled
            && candidate.diagnostics.longestGap > Self.gapDumpThreshold
        if lostGround {
            let timeline = timelineDump()
            Log.recog.notice("""
                笔画 #\(number, privacy: .public) 事件线（ms,x,y,到达延迟ms）：\(timeline, privacy: .public)
                """)
            if let window = worstGapWindow() {
                let freshness = hidFreshnessDump(
                    windowStart: window.start - 0.03,
                    windowEnd: window.end + 0.03
                )
                if !freshness.isEmpty {
                    Log.recog.notice("""
                        笔画 #\(number, privacy: .public) HID 新鲜度（ms,距上次 HID 拖拽 ms）：\(freshness, privacy: .public)
                        """)
                }
            }
        }
        trailTimeline.removeAll(keepingCapacity: true)
        hidFreshnessTimeline.removeAll(keepingCapacity: true)

        record(match, nearest: nearest, candidate: candidate, resolved: resolved)
        publishCompletion(candidate, name: match?.intent.name)

        if let match {
            Log.recog.notice("""
                命中手势「\(match.intent.name, privacy: .public)」\
                （距离 \(match.distance, privacy: .public) [\(match.metric == .structure ? "形状" : "弧长", privacy: .public)]，\
                目标 \(resolved.displayName, privacy: .public)，\
                \(candidate.stroke.points.count, privacy: .public) 个轨迹点，\
                绘制中预览「\(previewAtRelease ?? "无", privacy: .public)」）
                """)
            if Diagnostics.isEnabled, match.distance > 0.10 || lostGround {
                // 贴线命中 / 丢了地：和未识别的那几笔放在一起比，才知道阈值该往哪挪。
                let diagnostic = diagnosticsLine(candidate: candidate, nearest: nearest)
                Log.recog.notice("""
                    命中诊断 #\(number, privacy: .public)：\(diagnostic, privacy: .public)
                    """)
            }
            onGestureMatched?(GestureOutcome(
                match: match,
                candidate: candidate,
                target: resolved,
                windowID: windowID,
                recognizedAt: MonotonicClock.now
            ))
        } else {
            // notice 级而不是 debug 级：debug 默认不落盘，而「识别了却没动作」恰恰可能是
            // 最终判定没过（松手前的绿色预览误导），这一条必须留痕（2026-10-19 报告）。
            Log.recog.notice("""
                未识别：\(candidate.stroke.points.count, privacy: .public) 点、\
                长度 \(candidate.stroke.pathLength, privacy: .public)、\
                目标 \(resolved.displayName, privacy: .public)、\
                最近的是「\(nearest?.intent.name ?? "无候选", privacy: .public)」\
                距离 \(nearest?.distance ?? .infinity, privacy: .public)、\
                绘制中预览「\(previewAtRelease ?? "无", privacy: .public)」
                """)
            if Diagnostics.isEnabled {
                // 只有 ZWG_DIAG=1 时才拼这些字符串：轨迹点序列要逐点格式化，平时不该付这个开销。
                let diagnostic = diagnosticsLine(candidate: candidate, nearest: nearest)
                Log.recog.notice("""
                    未识别诊断 #\(number, privacy: .public)：\(diagnostic, privacy: .public)
                    """)
                let trajectory = pointsDump(candidate.stroke.points)
                // notice 级而不是 debug 级：debug 默认不落盘，只有挂着 `log stream` 才看得到，
                // 而这条序列是离线复算这一笔的唯一原始数据（未识别才打，量很小）。
                Log.recog.notice("""
                    笔画 #\(number, privacy: .public) 轨迹（\(candidate.stroke.points.count, privacy: .public) 点）：\
                    \(trajectory, privacy: .public)
                    """)
            }
            // Deliberately does **not** replay the drag back to the system.
            //
            // A stroke that got this far moved past the drag threshold, so the user was drawing
            // a gesture, not clicking. Replaying it would drop a context menu on screen for a
            // gesture that simply was not recognised. A press that never became a gesture — no
            // movement, or held still past the start-drag timeout — still replays as a normal
            // click, which is handled by the engine's `.replay` effect and is unaffected by this.
            //
            // The trail still fades out, so an unrecognised gesture is visibly acknowledged.
        }
    }

    private func captureTargetIfNeeded(for state: EngineState) {
        guard case .pending(let press) = state else {
            if case .drawing = state { return }
            pressTarget = nil
            pressWindowID = nil
            return
        }
        guard pressTarget == nil else { return }

        let context = recognitionLock.withLock { recognition.context }
        // In focused mode the probe is usually unnecessary, so only pay for it when the result
        // can change the answer.
        let probe = needsWindowProbe(for: context) ? WindowProbe.probe(at: press.startPoint) : nil
        pressWindowID = probe?.windowID
        pressTarget = resolveTarget(at: press.startPoint, in: context, probe: probe)
    }

    private func needsWindowProbe(for context: RecognitionContext) -> Bool {
        switch context.targetMode {
        case .underCursor: true
        case .focused: context.focusedIdentity?.bundleIdentifier == "com.apple.finder"
        }
    }

    /// Works out which application (or the desktop) the gesture is aimed at.
    ///
    /// Probing the window server costs a few milliseconds, and this runs on the tap thread, so
    /// `focused` mode skips the probe entirely unless the focused application is Finder — the
    /// only case where the desktop matters.
    private func resolveTarget(
        at point: CGPoint,
        in context: RecognitionContext,
        probe providedProbe: WindowProbe.Result? = nil
    ) -> WGResolvedTarget {
        if case .focused = context.targetMode,
           let focused = context.focusedIdentity,
           focused.bundleIdentifier != "com.apple.finder"
        {
            return TargetResolver.resolve(
                config: context.config,
                application: focused,
                isOverDesktop: false,
                mode: context.targetMode
            )
        }

        let probe = providedProbe ?? WindowProbe.probe(at: point)

        let application: WGApplicationIdentity?
        switch context.targetMode {
        case .underCursor:
            application = probe.flatMap { context.identity(for: $0.pid) }
        case .focused:
            application = context.focusedIdentity
        }

        // The desktop is Finder's window at a lower layer; only treat it as the desktop when the
        // point really landed there.
        let isOverDesktop = probe?.isDesktop == true
            && (application?.bundleIdentifier ?? "com.apple.finder") == "com.apple.finder"

        return TargetResolver.resolve(
            config: context.config,
            application: application,
            isOverDesktop: isOverDesktop,
            mode: context.targetMode
        )
    }

    private func record(
        _ match: RecognitionMatch?,
        nearest: RecognitionMatch?,
        candidate: GestureCandidate,
        resolved: WGResolvedTarget
    ) {
        snapshotLock.withLock {
            var next = snapshotStorage
            next.lastGestureName = match?.intent.name
            next.lastGestureDistance = match?.distance
            next.lastGestureMetric = match?.metric
            next.nearestGestureName = match == nil ? nearest?.intent.name : nil
            next.nearestGestureDistance = match == nil ? nearest?.distance : nil
            next.nearestGestureMetric = match == nil ? nearest?.metric : nil
            next.strokeStart = candidate.stroke.startPoint
            next.strokeEnd = candidate.stroke.endPoint
            next.strokeLength = candidate.stroke.pathLength
            next.targetName = resolved.displayName
            if match != nil { next.matchedCount += 1 }
            snapshotStorage = next
        }
    }

    /// Records that a command ran, for the debug HUD. Safe to call from any thread.
    func noteExecuted(_ summary: String) {
        snapshotLock.withLock { snapshotStorage.lastExecuted = summary }
    }

    /// Records how long the tap thread's match took to reach the main actor, and complains when it
    /// is long enough for the user to feel it.
    ///
    /// The whole point of the split between `applyConfiguration` and `updateTargeting` is that
    /// nothing expensive runs on this path (docs/ROADMAP.md §21), so this number is the check
    /// rather than an opinion.
    func noteRecognizedToExecution(since recognizedAt: TimeInterval) {
        let milliseconds = (MonotonicClock.now - recognizedAt) * 1000
        snapshotLock.withLock {
            snapshotStorage.lastHandoffMilliseconds = milliseconds
            snapshotStorage.worstHandoffMilliseconds = max(
                snapshotStorage.worstHandoffMilliseconds,
                milliseconds
            )
        }
        if milliseconds > 50 {
            Log.recog.warning("""
                识别完成到开始执行隔了 \(milliseconds, privacy: .public) ms —— \
                主线程被占住了，检查是否有耗时工作跑在了这条路径上
                """)
        }
    }

    // MARK: - On-screen trail

    /// Publishes what the overlay should draw.
    ///
    /// The live gesture name is computed *before* taking `overlayLock`, so the lock order stays
    /// one-way (`overlayLock` may take nothing, `recognitionLock` may take nothing) and the two
    /// can never deadlock.
    private func publishTrail(state: EngineState, effect: EngineEffect) {
        switch state {
        case .drawing(let gesture):
            let name = previewName(for: gesture)
            overlayLock.withLock {
                overlayStorage = OverlayState(
                    phase: .drawing,
                    points: gesture.stroke.points,
                    gestureName: name,
                    // 一旦识别出来就立刻变绿，而不是等松手
                    isRecognized: name != nil,
                    completionSequence: completionCount,
                    publishedAt: MonotonicClock.now
                )
            }

        case .pending:
            // A new press starts: drop whatever the previous gesture left on screen.
            overlayLock.withLock {
                if overlayStorage.phase != .idle {
                    overlayStorage = OverlayState(phase: .idle, completionSequence: completionCount)
                }
            }

        case .idle, .passthrough:
            // Deliberately does nothing. The finished stroke's state is published by
            // `handleCompletedGesture`, and clearing it here would race with the very next mouse
            // move — which is what stopped the recognised colour from ever showing. The overlay
            // fades it out on its own, and the next press clears it.
            break
        }
    }

    /// Recognises the in-progress stroke at a low rate so the label updates live without
    /// spending the whole event budget on matching.
    private func previewName(for gesture: DrawingGesture) -> String? {
        let now = MonotonicClock.now
        guard now - lastPreviewAt >= Self.previewInterval else { return previewName }
        lastPreviewAt = now

        let snapshot = recognitionLock.withLock { recognition }
        let resolved = pressTarget ?? resolveTarget(at: gesture.stroke.startPoint, in: snapshot.context)
        guard let index = snapshot.index(for: resolved) else {
            previewName = nil
            return nil
        }
        previewName = snapshot.recognizer.recognize(
            stroke: gesture.stroke,
            button: gesture.button,
            modifiers: gesture.modifiers,
            in: index,
            triggerMatrix: resolved.triggerMatrix
        )?.intent.name
        return previewName
    }

    private func publishCompletion(_ candidate: GestureCandidate, name: String?) {
        overlayLock.withLock {
            completionCount += 1
            overlayStorage = OverlayState(
                phase: name == nil ? .unmatched : .matched,
                points: candidate.stroke.points,
                gestureName: name,
                isRecognized: name != nil,
                completionSequence: completionCount,
                publishedAt: MonotonicClock.now
            )
        }
        lastPreviewAt = 0
        previewName = nil
    }

    /// Clears the trail, e.g. when the emergency stop fires or the tap is torn down.
    private func clearTrail() {
        overlayLock.withLock {
            completionCount += 1
            overlayStorage = OverlayState(phase: .idle, completionSequence: completionCount)
        }
        lastPreviewAt = 0
        previewName = nil
        trailTimeline.removeAll(keepingCapacity: true)
    }

    // MARK: - Recording diagnostics (docs/PLAN-2026-10-18.md §3)

    /// Tap-thread confined: counts finished strokes so a log line can be matched to the moment the
    /// user remembers ("the one that failed").
    private var strokeNumber = 0
    /// Tap-thread confined: the `CGEvent` timestamp unit is confirmed once per process, against a
    /// real event — the only place where that can be settled (see `MonotonicClock`).
    private var didReportTimestampSelfCheck = false

    /// Tap-thread confined: every event of the stroke in flight, so a gap can be looked at as a
    /// *timeline* instead of two summary numbers that a still hand can fake
    /// (docs/PLAN-2026-10-18.md §3). Dumped only when the stroke actually lost ground.
    private var trailTimeline: [(timestamp: TimeInterval, point: CGPoint, arrivalDelay: TimeInterval)] = []
    /// Tap-thread confined: arrival time of the press that started the current stroke.
    private var pressArrival: TimeInterval = 0
    /// Tap-thread confined: the state the previous event left the engine in, so a new press can be
    /// told apart from a continuation of the same one.
    private var lastTimelineState: EngineState = .idle
    /// Tap-thread confined: **HID 事件新鲜度**时间线，由心跳在笔画进行中采样。
    ///
    /// 这是那个决定性问题的答案。问的是 `CGEventSource.secondsSinceLastEventType(.hidSystemState,…)`：
    /// 它记的是事件进入窗口服务器**之前**的时刻，因此包含**我们从没收到过**的事件。空档窗口里
    /// 这个值一直很小 ⇒ 事件确实存在、是我们的 session tap 没拿到（→ 换 `cghidEventTap`）；
    /// 它跟着空档一起涨到几百毫秒 ⇒ 指针流本来就是安静的（→ 鼠标/蓝牙那一侧）。
    ///
    /// 前两版探针想读「系统光标位置」，实测在**窗口不吃鼠标事件**的应用里，`NSEvent.mouseLocation`
    /// 与 `CGEvent(source: nil)` 都返回一个整条笔画都不变的过期值 —— 那条路在我们进程里走不通。
    private var hidFreshnessTimeline: [(timestamp: TimeInterval, secondsSinceLast: TimeInterval)] = []
    /// Tap-thread confined: whether a press/stroke is in flight (drives the cursor sampling).
    private var strokeInFlight = false
    /// Tap-thread confined: heartbeat gap and slowest callback inside the current stroke — together
    /// they answer "was our thread even running while the events were missing".
    private var maxHeartbeatGap: TimeInterval = 0
    private var maxCallbackDuration: TimeInterval = 0
    private var heartbeatTimer: CFRunLoopTimer?
    private var lastHeartbeatAt: TimeInterval = 0
    private static let heartbeatInterval: TimeInterval = 0.02
    /// How much recorded distance has to go missing before a stroke is worth dumping.
    private static let gapDumpThreshold: CGFloat = 20

    /// Confirms, once, which unit a real `CGEvent.timestamp` is in.
    ///
    /// This is not ceremony: the first version of this code assumed mach ticks (as
    /// `MonotonicClock`'s old comment claimed) and the first real event proved it wrong —
    /// `957959553683916` is 957 959.5537 s, i.e. **nanoseconds** since boot.
    private func reportTimestampSelfCheckIfNeeded(_ event: CGEvent) {
        guard !didReportTimestampSelfCheck else { return }
        didReportTimestampSelfCheck = true

        let raw = event.timestamp
        let now = MonotonicClock.now
        let unit = MonotonicClock.eventTimestampUnit(raw, now: now)
        switch unit {
        case .nanoseconds, .machTicks:
            let unitName = unit == .nanoseconds ? "纳秒" : "mach tick 兜底"
            let converted = MonotonicClock.seconds(fromEventTimestamp: raw)
            Log.input.notice("""
                CGEvent 时间戳自检通过：raw \(raw, privacy: .public) 按「\(unitName, privacy: .public)」→ \
                \(converted, privacy: .public) s，当前时钟 \(now, privacy: .public) s（晚 \
                \(Int((now - converted) * 1000), privacy: .public) ms）
                """)
        case .unrecognised:
            Log.input.warning("""
                CGEvent 时间戳自检失败：raw \(raw, privacy: .public) → 纳秒 \
                \(MonotonicClock.readAsNanoseconds(raw), privacy: .public) s / tick \
                \(MonotonicClock.readAsTicks(raw), privacy: .public) s，当前时钟 \
                \(now, privacy: .public) s；事件自身时间戳本次不参与诊断
                """)
        }
    }

    // MARK: - Timeline diagnostics (docs/PLAN-2026-10-18.md §3)

    /// 20 ms 心跳挂在 tap 线程自己的 run loop 上。
    ///
    /// 它就是「空档期间我们的线程有没有在跑」这个问题的答案：线程被卡住时心跳会一起停，
    /// 于是空档长度会出现在心跳间隔里；线程在跑、系统没给事件时心跳是准的。
    private func installHeartbeat() {
        guard heartbeatTimer == nil else { return }
        lastHeartbeatAt = MonotonicClock.now
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + Self.heartbeatInterval,
            Self.heartbeatInterval,
            0,
            0
        ) { [weak self] _ in
            self?.heartbeatFired()
        }
        heartbeatTimer = timer
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .defaultMode)
    }

    private func cancelHeartbeat() {
        if let heartbeatTimer {
            CFRunLoopTimerInvalidate(heartbeatTimer)
        }
        heartbeatTimer = nil
    }

    private func heartbeatFired() {
        let now = MonotonicClock.now
        maxHeartbeatGap = max(maxHeartbeatGap, now - lastHeartbeatAt)
        lastHeartbeatAt = now
        guard strokeInFlight, hidFreshnessTimeline.count < 200 else { return }
        let secondsSinceLastDrag = CGEventSource.secondsSinceLastEventType(
            .hidSystemState,
            eventType: .rightMouseDragged
        )
        hidFreshnessTimeline.append((timestamp: now, secondsSinceLast: secondsSinceLastDrag))
    }

    /// Keeps the per-event timeline of the stroke in flight; cleared when a stroke ends.
    private func recordDiagnosticTimeline(_ event: PointerEvent, state: EngineState) {
        guard Diagnostics.isEnabled else { return }
        strokeInFlight = {
            switch state {
            case .pending, .drawing: true
            case .idle, .passthrough: false
            }
        }()
        switch state {
        case .pending:
            // 一次「按下」开始：上一次没成手势的残留（普通点击/起始超时）在这里清掉，
            // 否则时间线会把两次不相关的动作连成一条假的 577pt 大空档。
            var continuingPress = false
            if case .pending = lastTimelineState { continuingPress = true }
            if !trailTimeline.isEmpty, !continuingPress {
                trailTimeline.removeAll(keepingCapacity: true)
            }
            if trailTimeline.isEmpty {
                pressArrival = event.timestamp
                maxHeartbeatGap = 0
                maxCallbackDuration = 0
                hidFreshnessTimeline.removeAll(keepingCapacity: true)
            }
        case .drawing:
            break
        default:
            // **不要在这里清**：`.up` 会把状态带回 `.idle`，而这一笔的诊断正是在它之后才落盘 ——
            // 清在这里等于在 dump 之前把时间线擦掉（2026-10-18 19:02 那一轮整轮只剩「事件太少」）。
            // 清空只有三处负责：落盘之后、clearTrail()、以及下一次「按下」时。
            lastTimelineState = state
            return
        }
        lastTimelineState = state
        guard trailTimeline.count < 600 else { return }
        trailTimeline.append((
            timestamp: event.timestamp,
            point: event.location,
            arrivalDelay: event.timestamp - (event.sourceTimestamp ?? event.timestamp)
        ))
    }

    /// HID 新鲜度（`距上次 HID 拖拽事件多少 ms`）在最大空档附近的取样，`ms,秒` 形式。
    private func hidFreshnessDump(windowStart: TimeInterval, windowEnd: TimeInterval) -> String {
        let samples = hidFreshnessTimeline.filter { $0.timestamp >= windowStart && $0.timestamp <= windowEnd }
        guard let first = samples.first, samples.count > 2 else { return "" }
        return samples.map { sample in
            "\(Int((sample.timestamp - first.timestamp) * 1000)),"
                + "\(Int(sample.secondsSinceLast * 1000))"
        }.joined(separator: " ")
    }

    /// The largest gap's start/end, in arrival-time terms.
    private func worstGapWindow() -> (start: TimeInterval, end: TimeInterval)? {
        guard trailTimeline.count > 2 else { return nil }
        var worstIndex = 1
        var worstGap: TimeInterval = 0
        for index in 1..<trailTimeline.count {
            let gap = trailTimeline[index].timestamp - trailTimeline[index - 1].timestamp
            if gap > worstGap {
                worstGap = gap
                worstIndex = index
            }
        }
        return (trailTimeline[worstIndex - 1].timestamp, trailTimeline[worstIndex].timestamp)
    }

    /// The events around the largest gap, as `ms,x,y,到达延迟ms` from the first one in the window.
    private func timelineDump() -> String {
        guard trailTimeline.count > 2 else { return "（事件太少，无法看时间线）" }
        var worstIndex = 1
        var worstGap: TimeInterval = 0
        for index in 1..<trailTimeline.count {
            let gap = trailTimeline[index].timestamp - trailTimeline[index - 1].timestamp
            if gap > worstGap {
                worstGap = gap
                worstIndex = index
            }
        }
        let low = max(0, worstIndex - 14)
        let high = min(trailTimeline.count, worstIndex + 14)
        let origin = trailTimeline[low].timestamp
        var out = "最大事件间隔 \(Int(worstGap * 1000))ms；"
        for index in low..<high {
            let entry = trailTimeline[index]
            if index > low { out += " " }
            out += "\(Int((entry.timestamp - origin) * 1000)),\(Int(entry.point.x.rounded())),"
            out += "\(Int(entry.point.y.rounded())),\(Int(entry.arrivalDelay * 1000))"
        }
        return out
    }

    /// One line that answers "why was this stroke recorded / recognised like that".
    private func diagnosticsLine(candidate: GestureCandidate, nearest: RecognitionMatch?) -> String {
        let diagnostics = candidate.diagnostics
        let structure = StrokeStructure.make(from: candidate.stroke.points)?.summary() ?? "—"
        let nearestStructure = nearest
            .flatMap { $0.intent.strokeStep?.drawingOrderPoints }
            .flatMap { StrokeStructure.make(from: $0)?.summary() } ?? "—"
        let nearestText = nearest.map {
            "最近「\($0.intent.name)」距离 \(String(format: "%.3f", $0.distance)) 结构 \(nearestStructure)"
        } ?? "无候选"

        return """
            \(candidate.stroke.points.count) 点、长度 \(String(format: "%.1f", candidate.stroke.pathLength))、\
            时长 \(Int(candidate.stroke.duration * 1000))ms、\
            交付 \(diagnostics.deliveredDragEvents) 事件、收点 \(diagnostics.keptSamples)、\
            丢弃 \(diagnostics.rejectedTooClose + diagnostics.rejectedTooSoon)\
            （太近 \(diagnostics.rejectedTooClose) / 太早 \(diagnostics.rejectedTooSoon)）、\
            最长空档 \(String(format: "%.1f", diagnostics.longestGap))pt、\
            轨迹尖端最旧 \(Int(diagnostics.maxSampleAge * 1000))ms、\
            最大到达延迟 \(String(format: "%.1f", diagnostics.maxArrivalDelay * 1000))ms、\
            线程心跳最大 \(Int(maxHeartbeatGap * 1000))ms、回调最慢 \(Int(maxCallbackDuration * 1000))ms、\
            实时结构 \(structure)；\(nearestText)
            """
    }

    /// The raw trajectory, so a failing stroke can be replayed offline instead of guessed at.
    private func pointsDump(_ points: [CGPoint], limit: Int = 160) -> String {
        var out = ""
        out.reserveCapacity(min(points.count, limit) * 9 + 16)
        for (index, point) in points.enumerated() {
            if index == limit {
                out += " …（共 \(points.count) 点）"
                break
            }
            if index > 0 { out += " " }
            out += "\(Int(point.x.rounded())),\(Int(point.y.rounded()))"
        }
        return out
    }

    // MARK: - Start-drag timeout
    //
    // The timer lives on the tap thread's run loop. Two rules keep it honest:
    //
    // 1. The delay is always *relative* to the moment it is armed. Wall-clock or mach-time
    //    arithmetic against `event.timestamp` is never used, because that timestamp is not on
    //    a known time base.
    // 2. Each timer remembers which press it belongs to, so a late fire cannot cut short a
    //    later press.

    private func rescheduleStartDragTimeout(for state: EngineState) {
        guard case .pending(let press) = state else {
            cancelPendingTimer()
            return
        }
        guard armedPressStartedAt != press.startedAt else { return }

        cancelPendingTimer()
        armedPressStartedAt = press.startedAt

        let fireDate = CFAbsoluteTimeGetCurrent() + engine.settings.startDragTimeout
        let timer = CFRunLoopTimerCreateWithHandler(
            kCFAllocatorDefault,
            fireDate,
            0, // one-shot
            0,
            0
        ) { [weak self] _ in
            self?.startDragTimeoutFired()
        }
        pendingTimer = timer
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), timer, .defaultMode)
    }

    private func cancelPendingTimer() {
        if let pendingTimer {
            CFRunLoopTimerInvalidate(pendingTimer)
        }
        pendingTimer = nil
        armedPressStartedAt = nil
    }

    private func startDragTimeoutFired() {
        pendingTimer = nil
        let armed = armedPressStartedAt
        armedPressStartedAt = nil

        let decision = engine.startDragTimeoutFired(
            now: MonotonicClock.now,
            expectingPressStartedAt: armed
        )
        perform(decision.effect)
        updateSnapshot(with: decision.effect, state: decision.state, isTimeout: true)
    }

    // MARK: - Snapshot

    private func updateSnapshot(
        with effect: EngineEffect,
        state: EngineState,
        isTimeout: Bool = false
    ) {
        // Read before taking `snapshotLock`: the two locks are never nested anywhere in this class
        // (docs/ROADMAP.md §8).
        let indexBuilds = recognitionLock.withLock { recognition.indexBuildCount }
        snapshotLock.withLock {
            var next = snapshotStorage
            next.eventCount += 1
            next.stateName = state.name
            next.tapStatus = Self.describe(tap.status)
            next.indexBuildCount = indexBuilds
            if isTimeout { next.timeoutCount += 1 }
            switch effect {
            case .passThrough:
                next.lastEffect = "passThrough"
            case .suppress:
                next.lastEffect = "suppress"
            case .replay(let events):
                next.lastEffect = "replay(\(events.count))"
                next.replayCount += 1
            case .gestureCompleted(let candidate):
                next.lastEffect = "gestureCompleted"
                next.gestureCount += 1
                next.strokeStart = candidate.stroke.startPoint
                next.strokeEnd = candidate.stroke.endPoint
            }
            switch state {
            case .drawing(let gesture):
                next.strokePointCount = gesture.stroke.points.count
            default:
                next.strokePointCount = 0
            }
            snapshotStorage = next
        }
    }

    private static func describe(_ status: EventTapController.Status) -> String {
        switch status {
        case .stopped: "stopped"
        case .running: "running"
        case .systemDisabled: "systemDisabled"
        case .gaveUp(let count): "gaveUp(\(count))"
        case .failed(let reason): "failed: \(reason)"
        }
    }

    // MARK: - CGEvent translation

    static func pointerEvent(from event: CGEvent) -> PointerEvent? {
        let location = event.location
        // Stamp with our own monotonic clock rather than `event.timestamp`: see `MonotonicClock`
        // for why the Quartz timestamp must not be mixed with other clocks.
        let timestamp = MonotonicClock.now
        // The event's *own* time, converted to the same base — diagnostics only, and only when the
        // conversion looks sane (see `MonotonicClock.isPlausible`). It must never reach the engine's
        // timing logic.
        let converted = MonotonicClock.seconds(fromEventTimestamp: event.timestamp)
        let sourceTimestamp = MonotonicClock.isPlausible(converted) ? converted : nil

        func make(_ kind: PointerEvent.Kind) -> PointerEvent {
            PointerEvent(
                kind: kind,
                location: location,
                timestamp: timestamp,
                sourceTimestamp: sourceTimestamp
            )
        }

        switch event.type {
        case .leftMouseDown:
            return make(.down(.left))
        case .leftMouseUp:
            return make(.up(.left))
        case .leftMouseDragged:
            return make(.drag(.left))

        case .rightMouseDown:
            return make(.down(.right))
        case .rightMouseUp:
            return make(.up(.right))
        case .rightMouseDragged:
            return make(.drag(.right))

        case .otherMouseDown, .otherMouseUp, .otherMouseDragged:
            guard let button = buttonNumber(of: event) else { return nil }
            let kind: PointerEvent.Kind = switch event.type {
            case .otherMouseDown: .down(button)
            case .otherMouseUp: .up(button)
            default: .drag(button)
            }
            return make(kind)

        case .mouseMoved:
            return make(.move)

        case .scrollWheel:
            return make(.scroll(
                deltaX: event.getDoubleValueField(.scrollWheelEventDeltaAxis2),
                deltaY: event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            ))

        default:
            return nil
        }
    }

    private static func buttonNumber(of event: CGEvent) -> MouseButton? {
        let raw = event.getIntegerValueField(.mouseEventButtonNumber)
        return MouseButton(rawValue: Int(raw))
    }
}
