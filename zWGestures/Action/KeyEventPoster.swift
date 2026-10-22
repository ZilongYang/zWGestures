import AppKit
import CoreGraphics
import Foundation

/// Posts synthetic keyboard events.
enum KeyEventPoster {
    private static let syntheticMarker = SyntheticEventPoster.userDataMagic

    /// Plays one key combination: press the modifiers, press the key, release everything.
    ///
    /// Real modifier key presses are emitted rather than only setting the flag bits on the main
    /// key event, because some applications and system-wide shortcuts track modifier state
    /// rather than reading the flags field. There are no early returns between the press and
    /// the release, so a modifier can never be left stuck down.
    ///
    /// **Small spacing between the events (2026-10-22).** Previously all four events were posted
    /// back to back in the same instant. When a shortcut intermittently "did nothing" while the
    /// target application was demonstrably frontmost and the executor had run without error, the
    /// remaining suspect is that a zero-gap burst can be coalesced or reordered before the
    /// receiving application derives its modifier state. A few milliseconds between the events is
    /// the standard hardening and costs nothing the user can feel.
    static func postKeyStroke(modifiers: [CGKeyCode], flags: CGEventFlags, keyCode: CGKeyCode) {
        guard let source = CGEventSource(stateID: .combinedSessionState) else {
            Log.action.error("无法创建事件源，按键未发送")
            return
        }

        // 诊断：发键**之前**系统认为哪些修饰键是按下的。卡住的 ⇧ 会把 ⌘W 变成 ⇧⌘W（关窗口而不是
        // 关标签），卡住的 ⌥ 会变成别的组合 —— 这类失败看起来正好是"发出去了但没反应"。
        let systemFlags = CGEventSource.flagsState(.combinedSessionState)
        var posted: [String] = []

        var accumulated: CGEventFlags = []
        for modifier in modifiers {
            accumulated.insert(flag(for: modifier))
            post(keyCode: modifier, down: true, flags: accumulated, source: source)
            posted.append("\(modifier)↓")
        }

        Thread.sleep(forTimeInterval: eventSpacing)
        post(keyCode: keyCode, down: true, flags: flags, source: source)
        posted.append("\(keyCode)↓")
        Thread.sleep(forTimeInterval: eventSpacing)
        post(keyCode: keyCode, down: false, flags: flags, source: source)
        posted.append("\(keyCode)↑")

        var remaining = flags
        for modifier in modifiers.reversed() {
            remaining.remove(flag(for: modifier))
            Thread.sleep(forTimeInterval: eventSpacing)
            post(keyCode: modifier, down: false, flags: remaining, source: source)
            posted.append("\(modifier)↑")
        }

        Log.action.notice("""
            发键 \(posted.joined(separator: " "), privacy: .public)\
            （距上一事件 \(Int(eventSpacing * 1000), privacy: .public) ms，\
            发键前系统修饰键 0x\(String(systemFlags.rawValue, radix: 16), privacy: .public)）
            """)
    }

    /// Gap between the synthetic events of one combination. 2 ms: enough to stop a burst from
    /// being collapsed, far below anything a person can perceive.
    private static let eventSpacing: TimeInterval = 0.002

    /// Posts ⌘C, for the web-search gesture's clipboard fallback.
    ///
    /// Marked as synthetic like every other event we post, so nothing of ours reacts to it — in
    /// particular the emergency-stop key monitor skips synthetic events (docs/ROADMAP.md §23).
    static func postCopyShortcut() {
        postKeyStroke(modifiers: [0x37], flags: .maskCommand, keyCode: 0x08)
    }

    private static func post(keyCode: CGKeyCode, down: Bool, flags: CGEventFlags, source: CGEventSource) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else {
            Log.action.error("无法构造按键事件 keyCode=\(keyCode, privacy: .public)")
            return
        }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: syntheticMarker)
        event.post(tap: .cghidEventTap)
    }

    private static func flag(for modifierKeyCode: CGKeyCode) -> CGEventFlags {
        switch modifierKeyCode {
        case 0x37, 0x36: .maskCommand
        case 0x38, 0x3C: .maskShift
        case 0x3A, 0x3D: .maskAlternate
        case 0x3B, 0x3E: .maskControl
        case 0x39: .maskAlphaShift
        case 0x3F: .maskSecondaryFn
        default: []
        }
    }
}

/// Posts the media and brightness keys.
///
/// These are not regular key codes: they go through the `systemDefined` event subtype that the
/// `NX_KEYTYPE_*` constants describe.
enum SystemFunctionPoster {
    private static let subtypeAuxControlButtons: Int16 = 8
    /// `NX_KEYDOWN` shifted into the high byte.
    private static let keyDownData: Int = 0x0A00
    private static let keyUpData: Int = 0x0B00

    static func post(_ function: WGSystemFunction) {
        for data in [keyDownData, keyUpData] {
            guard let event = NSEvent.otherEvent(
                with: .systemDefined,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                subtype: subtypeAuxControlButtons,
                data1: (keyType(of: function) << 16) | data,
                data2: -1
            ) else {
                Log.action.error("无法构造系统功能键事件")
                continue
            }
            if let cgEvent = event.cgEvent {
                cgEvent.setIntegerValueField(.eventSourceUserData, value: SyntheticEventPoster.userDataMagic)
                cgEvent.post(tap: .cghidEventTap)
            }
        }
    }

    /// `NX_KEYTYPE_*` values live with the command model so they can be unit tested.
    static func keyType(of function: WGSystemFunction) -> Int {
        function.nxKeyType
    }
}
