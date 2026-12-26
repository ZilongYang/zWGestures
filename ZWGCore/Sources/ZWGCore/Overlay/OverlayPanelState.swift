import CoreGraphics

/// Decides when the overlay's full-screen panels may be on screen.
///
/// Since 2026-12-22 no overlay panel stays on screen while idle. macOS 27's App Store treats a
/// transparent shielding-level window above its payment sheet as an occlusion and never draws
/// the Install / purchase button (`docs/BUG-2026-12-22-appstore-payment-sheet-occluded.md`).
/// A panel is justified only while there is a visible trail (content with alpha > 0).
public struct OverlayPanelState: Sendable, Equatable {
    public enum Transition: Sendable, Equatable {
        case none
        case show
        case hide
    }

    /// Whether the controller currently has its panels ordered in.
    public private(set) var isShown = false

    public init() {}

    /// Feeds the current display inputs and reports whether the panels need ordering in or out.
    @discardableResult
    public mutating func update(showPath: Bool, hasTrail: Bool, alpha: CGFloat) -> Transition {
        let shouldShow = showPath && hasTrail && alpha > 0
        guard shouldShow != isShown else { return .none }
        isShown = shouldShow
        return shouldShow ? .show : .hide
    }

    /// Call after the panels are removed or recreated: fresh panels start hidden.
    public mutating func forgetPanels() {
        isShown = false
    }
}
