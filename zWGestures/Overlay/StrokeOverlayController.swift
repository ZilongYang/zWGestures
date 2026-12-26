import AppKit
import CoreGraphics
import Foundation

/// Draws the gesture trail and the recognised gesture's name.
///
/// One panel per screen, above everything including full-screen applications, and completely
/// transparent to the mouse. The trail is redrawn from a `Task` loop rather than a `Timer`
/// because `Timer` blocks would force `MainActor.assumeIsolated`, which has crashed this app
/// before (see the development conventions in README.md).
@MainActor
final class StrokeOverlayController {
    private let coordinator: InputCoordinator
    private var style: OverlayStyle

    private var panels: [OverlayPanel] = []
    /// Whether those panels are currently ordered in. Idle must be `false`: a transparent
    /// shielding-level window left on screen makes macOS 27's App Store treat its payment sheet as
    /// occluded and omit the Install / purchase button
    /// (`docs/BUG-2026-12-22-appstore-payment-sheet-occluded.md`).
    private var panelState = OverlayPanelState()
    private var refreshTask: Task<Void, Never>?

    private var state = OverlayState()
    private var lastSequence = 0
    /// Diagnostics for the trail-age measurement (`docs/PLAN-2026-10-18.md` §3): largest
    /// publish→draw age seen during the stroke in progress, and how many frames it took.
    private var strokeMaxAge: TimeInterval = 0
    private var strokeFrames = 0
    /// 叠加层自己的心跳：主线程若被卡住，这一项会先显形。
    private var maxFrameGap: TimeInterval = 0
    private var lastFrameAt: TimeInterval = 0
    /// 一帧里我们自己的活儿（取状态 + 算失效矩形 + 提交）最慢花了多久。它和「帧间隔」一起，
    /// 用来分清「是我们这帧太重」还是「主线程被别人占住」。
    private var maxFrameWork: TimeInterval = 0
    /// The finished stroke that is currently being animated, frozen when it completed.
    ///
    /// Pinned deliberately: live state keeps arriving (every mouse move publishes something), so
    /// animating straight from it meant the recognised colour was often overwritten before it
    /// could be seen.
    private var completedState: OverlayState?
    /// Time the last stroke finished, used to drive the hold-then-fade animation.
    private var completedAt: TimeInterval?

    /// How long the finished trail stays fully visible before fading.
    private let holdDuration: TimeInterval = 0.5
    /// How long the fade takes.
    private let fadeDuration: TimeInterval = 0.5
    /// 16ms 是「一帧刷新周期」，但**从事件发布到这一帧画出来**的延迟 = 轮询等待 + 提交 + 合成，
    /// 所以实际到眼睛里的滞后比 16ms 大一倍。2026-10-18 实测每笔的「最大帧间隔」是 22–209ms，
    /// 用户说的「不跟手」量到的就是它（docs/PLAN-2026-10-18.md §3）。这里先把轮询间隔减半，
    /// 剩下的（主线程被别人占住）由「最大帧间隔 + 单帧耗时」两项继续盯着。
    private let refreshInterval = Duration.milliseconds(8)

    init(coordinator: InputCoordinator, style: OverlayStyle = OverlayStyle()) {
        self.coordinator = coordinator
        self.style = style
    }

    func apply(style: OverlayStyle) {
        self.style = style
        guard !style.showPath else { return }

        // 关掉「显示轨迹」必须立刻撤下已经上屏的窗口，不能等下一笔手势。先按“空轨迹”清掉视图，
        // 再真正把清空帧画进 backing store，最后 orderOut。
        let transition = panelState.update(showPath: false, hasTrail: !state.isEmpty, alpha: 1)
        guard transition == .hide else { return }
        clearViews()
        orderPanelsOut()
    }

    func start() {
        guard refreshTask == nil else { return }
        rebuildPanels()
        observeScreenChanges()
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.refresh()
                do {
                    try await Task.sleep(for: self.refreshInterval)
                } catch {
                    return
                }
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        panelState.forgetPanels()
    }

    // MARK: - Screens

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.rebuildPanels()
            }
        }
    }

    private func rebuildPanels() {
        for panel in panels { panel.orderOut(nil) }
        panelState.forgetPanels()
        panels = NSScreen.screens.map { screen in
            OverlayPanel(screen: screen)
        }
        // Fresh panels stay hidden until the next refresh has an actual trail to draw (or until a
        // stroke in progress publishes its next frame, at most one 8 ms tick from now).
    }

    /// Orders the panels in only when there is a trail to show, and back out as soon as it is gone.
    private func updatePanelVisibility(for transition: OverlayPanelState.Transition) {
        switch transition {
        case .show:
            for panel in panels {
                panel.orderFrontRegardless()
                // Draw the first frame now instead of waiting for the next display cycle: the
                // window only comes on screen at the moment a stroke starts.
                panel.view.displayIfNeeded()
            }
        case .hide:
            orderPanelsOut()
        case .none:
            break
        }
    }

    private func orderPanelsOut() {
        for panel in panels {
            // 隐藏窗口不会自己重绘。先把最后一帧的清空（旧轨迹）真正画进 backing store，再撤下，
            // 否则下次复用同一个窗口时 layer 里还留着旧像素，会变成残影。
            panel.view.displayIfNeeded()
            panel.orderOut(nil)
        }
    }

    /// Resets every view to "nothing to draw" and marks exactly the old trail area for clearing.
    private func clearViews() {
        for panel in panels {
            if let invalidate = panel.view.update(state: OverlayState(), style: style, alpha: 0) {
                panel.view.setNeedsDisplay(invalidate)
            }
        }
    }

    // MARK: - Refresh

    private func refresh() {
        let workStartedAt = MonotonicClock.now
        defer { maxFrameWork = max(maxFrameWork, MonotonicClock.now - workStartedAt) }

        let next = coordinator.overlayState()
        let now = MonotonicClock.now

        if lastFrameAt > 0 {
            maxFrameGap = max(maxFrameGap, now - lastFrameAt)
        }
        lastFrameAt = now

        // 轨迹时效（诊断）：这一帧画的是「多久以前的手」。这是「不跟手」的直接量值 —— 它只覆盖
        // 「拦截器发布 → 叠加层绘制」这一段，采样闸门造成的滞后由 StrokeDiagnostics.maxSampleAge 量
        // （docs/PLAN-2026-10-18.md §3.1）。
        if next.phase == .drawing, next.publishedAt > 0 {
            strokeMaxAge = max(strokeMaxAge, now - next.publishedAt)
            strokeFrames += 1
        }

        if next.completionSequence != lastSequence {
            lastSequence = next.completionSequence
            if strokeFrames > 0 {
                // 先取成局部量：os_log 的字符串插值是个闭包，直接读属性要写 self。
                let maxAgeMilliseconds = Int(strokeMaxAge * 1000)
                let frames = strokeFrames
                let frameGap = Int(maxFrameGap * 1000)
                let frameWork = Int(maxFrameWork * 1000)
                if Diagnostics.isEnabled {
                    Log.overlay.notice("""
                        轨迹时效：本笔最大 \(maxAgeMilliseconds, privacy: .public) ms\
                        （叠加层 \(frames, privacy: .public) 帧、最大帧间隔 \(frameGap, privacy: .public) ms、\
                        单帧最慢 \(frameWork, privacy: .public) ms）
                        """)
                }
                strokeMaxAge = 0
                strokeFrames = 0
                maxFrameGap = 0
                maxFrameWork = 0
            }
            switch next.phase {
            case .matched, .unmatched:
                completedState = next
                completedAt = MonotonicClock.now
            case .idle:
                completedState = nil
                completedAt = nil
            case .drawing:
                break
            }
        }

        // A stroke in progress always wins; otherwise the frozen completion keeps animating.
        state = next.phase == .drawing ? next : (completedState ?? next)

        let alpha = trailAlpha()
        let transition = panelState.update(
            showPath: style.showPath,
            hasTrail: !state.isEmpty,
            alpha: alpha
        )
        let visible = panelState.isShown
        for panel in panels {
            // Invalidate exactly the area the trail occupies (last frame ∪ this frame) instead of the
            // whole view. Redrawing a 12-megapixel layer every 16 ms made the fade advance in coarse
            // jumps, and a jump past `alpha == 0` used to leave a ghost of the trail on screen.
            let invalidate = panel.view.update(
                state: visible ? state : OverlayState(),
                style: style,
                alpha: alpha
            )
            if let invalidate, !invalidate.isEmpty {
                panel.view.setNeedsDisplay(invalidate)
            }
        }
        updatePanelVisibility(for: transition)
    }

    /// Full opacity while drawing and right after finishing, then fading out.
    private func trailAlpha() -> CGFloat {
        switch state.phase {
        case .idle:
            return 0
        case .drawing:
            return 1
        case .matched, .unmatched:
            guard let completedAt else { return 0 }
            let elapsed = MonotonicClock.now - completedAt
            if elapsed <= holdDuration { return 1 }
            let fade = (elapsed - holdDuration) / fadeDuration
            return CGFloat(max(0, 1 - fade))
        }
    }
}

// MARK: - Panel

private final class OverlayPanel: NSPanel {
    let screenReference: NSScreen
    let view: TrailView

    init(screen: NSScreen) {
        screenReference = screen
        view = TrailView(frame: CGRect(origin: .zero, size: screen.frame.size))

        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isMovable = false
        // Each stroke orders these panels in and back out again. AppKit's default order-in/out
        // animation would make the first trail frame wait ~100 ms and leave the window lingering
        // after the fade; a gesture trail must appear on the very next frame.
        animationBehavior = .none
        // Above full-screen applications and the menu bar's own level.
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        view.autoresizingMask = [.width, .height]
        contentView = view
    }

    /// `nonisolated` for the same reason as `TrailView.isFlipped`: AppKit can ask these from
    /// non-isolated event paths, and an isolated override makes the runtime check run there.
    nonisolated override var canBecomeKey: Bool { false }
    nonisolated override var canBecomeMain: Bool { false }
}

// MARK: - View

private final class TrailView: NSView {
    private var state = OverlayState()
    private var style = OverlayStyle()
    private var alpha: CGFloat = 1

    // `nonisolated` on purpose. `NSView` is main-actor isolated on this SDK, so an isolated
    // override gets a runtime "am I on the main actor?" check inserted — and AppKit reaches these
    // two from its tracking-area/hit-testing path (`_convertPoint_fromAncestor`), where that check
    // faulted and took the whole app down (crash report zWGestures-2026-09-28-211050.ips, SIGSEGV
    // inside swift_task_isMainExecutorImpl). Neither reads any state, so opting out costs nothing.
    nonisolated override var isFlipped: Bool { false }
    nonisolated override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// What the last frame actually painted, in view coordinates.
    ///
    /// Kept so the next update can invalidate that area *and* the area it is about to paint: the
    /// old pixels have to be erased, and neither the layer nor AppKit does that for us.
    private var painted: CGRect?

    /// Applies the new state.
    ///
    /// - Returns: the rectangle that must be invalidated, or `nil` when nothing on screen changes.
    @discardableResult
    func update(state: OverlayState, style: OverlayStyle, alpha: CGFloat) -> CGRect? {
        self.state = state
        self.style = style
        self.alpha = alpha
        let upcoming = paintRect()
        let invalidate = TrailBounds.union(painted, upcoming)
        painted = upcoming
        return invalidate
    }

    /// The area this state is about to paint, or `nil` when it paints nothing.
    private func paintRect() -> CGRect? {
        guard alpha > 0, state.points.count > 1 else { return nil }
        let points = state.points.map(localPoint(fromCG:))
        var rect = TrailBounds.of(points: points, lineWidth: style.lineWidth)
        if style.showGestureName, let name = state.gestureName, !name.isEmpty {
            let layout = labelLayout(for: name)
            let labelRect = CGRect(origin: layout.origin, size: layout.size).insetBy(dx: -5, dy: -5)
            rect = TrailBounds.union(rect, labelRect)
        }
        return rect
    }

    /// Where the gesture name goes. Shared by `paintRect()` and `drawLabel` so the invalidated area
    /// always matches what is drawn.
    private func labelLayout(for name: String) -> (origin: CGPoint, size: CGSize) {
        let size = NSAttributedString(
            string: name,
            attributes: [.font: NSFont.systemFont(ofSize: 22, weight: .semibold)]
        ).size()
        let centerY = localY(fromCGY: style.labelCenterY(screenHeight: primaryScreenHeight))
        return (CGPoint(x: bounds.midX - size.width / 2, y: centerY - size.height / 2), size)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Erase first. A layer-backed view keeps the previous frame's pixels, so without this the
        // old trail accumulates underneath the new one — a blurred afterimage of the gesture.
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        guard alpha > 0, !state.points.isEmpty, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        context.setShouldAntialias(true)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(style.lineWidth)

        let recognized = state.isRecognized
        let color = style.pathColor(recognized: recognized)
        context.setStrokeColor(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha * alpha)

        let points = state.points.map(localPoint(fromCG:))
        guard points.count > 1 else { return }
        context.beginPath()
        context.move(to: points[0])
        for point in points.dropFirst() {
            context.addLine(to: point)
        }
        context.strokePath()

        if style.showGestureName, let name = state.gestureName, !name.isEmpty {
            drawLabel(name, recognized: recognized)
        }
    }

    private func drawLabel(_ name: String, recognized: Bool) {
        let labelColor = style.labelColor(recognized: recognized)
        let color = NSColor(
            srgbRed: labelColor.red,
            green: labelColor.green,
            blue: labelColor.blue,
            alpha: labelColor.alpha * alpha
        )
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45 * alpha)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: color,
            .shadow: shadow,
        ]
        let text = NSAttributedString(string: name, attributes: attributes)
        text.draw(at: labelLayout(for: name).origin)
    }

    // MARK: - Coordinates

    /// CG global coordinates put the origin at the top-left of the primary display; AppKit puts
    /// it at the bottom-left. The overlay is the only place that has to know this.
    private var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? (window?.screen?.frame.maxY ?? bounds.height)
    }

    private func localPoint(fromCG point: CGPoint) -> CGPoint {
        let windowOrigin = window?.frame.origin ?? .zero
        return CGPoint(
            x: point.x - windowOrigin.x,
            y: (primaryScreenHeight - point.y) - windowOrigin.y
        )
    }

    private func localY(fromCGY y: CGFloat) -> CGFloat {
        let windowOrigin = window?.frame.origin.y ?? 0
        return (primaryScreenHeight - y) - windowOrigin
    }
}
