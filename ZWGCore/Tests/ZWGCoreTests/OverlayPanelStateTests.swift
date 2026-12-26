import CoreGraphics
import Testing

@testable import ZWGCore

@Suite("叠加层：面板是否上屏")
struct OverlayPanelStateTests {
    @Test("开着「显示轨迹」但空闲时，面板也不能在屏上")
    func idleWithShowPathStaysHidden() {
        var state = OverlayPanelState()
        #expect(state.update(showPath: true, hasTrail: false, alpha: 0) == .none)
        #expect(!state.isShown)

        // 淡出已经结束（没有点或 alpha 归零）时都必须撤下，不能只看 showPath。
        #expect(state.update(showPath: true, hasTrail: true, alpha: 0) == .none)
        #expect(!state.isShown)
        #expect(state.update(showPath: true, hasTrail: false, alpha: 1) == .none)
        #expect(!state.isShown)
    }

    @Test("有可见轨迹才上屏，淡出到零就撤下，中间帧不重复下指令")
    func showsOnlyWhileTrailIsVisible() {
        var state = OverlayPanelState()
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .show)
        #expect(state.isShown)
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .none)
        #expect(state.update(showPath: true, hasTrail: true, alpha: 0.4) == .none)
        #expect(state.update(showPath: true, hasTrail: true, alpha: 0) == .hide)
        #expect(!state.isShown)
        #expect(state.update(showPath: true, hasTrail: false, alpha: 0) == .none)
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .show)
    }

    @Test("关掉「显示轨迹」立刻要求撤下；之后再开也要等真正有轨迹")
    func turningShowPathOffHides() {
        var state = OverlayPanelState()
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .show)
        #expect(state.update(showPath: false, hasTrail: true, alpha: 1) == .hide)
        #expect(!state.isShown)
        #expect(state.update(showPath: false, hasTrail: false, alpha: 0) == .none)
        #expect(state.update(showPath: true, hasTrail: false, alpha: 0) == .none)
        #expect(!state.isShown)
    }

    @Test("面板重建后忘记旧的显示状态，有轨迹时重新上屏")
    func rebuiltPanelsStartHidden() {
        var state = OverlayPanelState()
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .show)
        state.forgetPanels()
        #expect(!state.isShown)
        #expect(state.update(showPath: true, hasTrail: true, alpha: 1) == .show)
    }
}
