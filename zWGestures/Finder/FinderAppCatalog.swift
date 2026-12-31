import AppKit
import Foundation

/// 检测本机已安装的编辑器 / 终端，并解析配置里记录的应用。
///
/// 只查 LaunchServices（`urlForApplication(withBundleIdentifier:)`），不扫描用户目录、不读文件内容。
@MainActor
enum FinderAppCatalog {
    private struct KnownApp {
        let bundleId: String
        let fallbackName: String
    }

    /// 优先级即默认编辑器的挑选顺序：常见代码编辑器优先，Xcode 靠后。
    private static let editorCandidates: [KnownApp] = [
        .init(bundleId: "com.microsoft.VSCode", fallbackName: "Visual Studio Code"),
        .init(bundleId: "com.todesktop.230313mzl4w4u92", fallbackName: "Cursor"),
        .init(bundleId: "dev.zed.Zed", fallbackName: "Zed"),
        .init(bundleId: "com.sublimetext.4", fallbackName: "Sublime Text"),
        .init(bundleId: "com.sublimetext.3", fallbackName: "Sublime Text"),
        .init(bundleId: "com.apple.dt.Xcode", fallbackName: "Xcode"),
        .init(bundleId: "com.coteditor.CotEditor", fallbackName: "CotEditor"),
        .init(bundleId: "com.panic.Nova", fallbackName: "Nova"),
        .init(bundleId: "com.barebones.bbedit", fallbackName: "BBEdit"),
    ]

    private static let terminalCandidates: [KnownApp] = [
        .init(bundleId: "com.apple.Terminal", fallbackName: "Terminal"),
        .init(bundleId: "com.googlecode.iterm2", fallbackName: "iTerm2"),
        .init(bundleId: "dev.warp.Warp-Stable", fallbackName: "Warp"),
        .init(bundleId: "com.mitchellh.ghostty", fallbackName: "Ghostty"),
        .init(bundleId: "net.kovidgoyal.kitty", fallbackName: "kitty"),
        .init(bundleId: "org.alacritty", fallbackName: "Alacritty"),
        .init(bundleId: "com.github.wez.wezterm", fallbackName: "WezTerm"),
    ]

    static func installedEditors() -> [FinderAppRef] {
        installed(candidates: editorCandidates)
    }

    static func installedTerminals() -> [FinderAppRef] {
        installed(candidates: terminalCandidates)
    }

    private static func installed(candidates: [KnownApp]) -> [FinderAppRef] {
        var seen = Set<String>()
        var result: [FinderAppRef] = []
        for candidate in candidates {
            guard seen.insert(candidate.bundleId).inserted else { continue }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: candidate.bundleId) else {
                continue
            }
            result.append(appRef(forApplicationAt: url, fallbackName: candidate.fallbackName))
        }
        return result
    }

    /// 把一个 `.app` 路径变成配置里记录的三元组。
    static func appRef(forApplicationAt url: URL, fallbackName: String? = nil) -> FinderAppRef {
        let bundle = Bundle(url: url)
        let name = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle?.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? (bundle?.localizedInfoDictionary?["CFBundleName"] as? String)
            ?? (bundle?.infoDictionary?["CFBundleName"] as? String)
            ?? fallbackName
            ?? url.deletingPathExtension().lastPathComponent
        return FinderAppRef(name: name, path: url.path, bundleId: bundle?.bundleIdentifier)
    }

    /// 记录里的应用是否还装在本机；路径失效时按 bundle ID 重新定位。
    static func resolvedURL(for ref: FinderAppRef) -> URL? {
        if FileManager.default.fileExists(atPath: ref.path) {
            return URL(fileURLWithPath: ref.path)
        }
        if let bundleId = ref.bundleId {
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
        }
        return nil
    }

    /// 配置里指定的编辑器可用就用它，否则取自动检测到的第一个；都没有返回 `nil`。
    static func effectiveEditor(config: FinderMenuConfig) -> FinderAppRef? {
        if let editor = config.editor, resolvedURL(for: editor) != nil {
            return editor
        }
        return installedEditors().first
    }

    /// 终端同理；都没有时退回系统自带的「终端」（若找不到则 `nil`）。
    static func effectiveTerminal(config: FinderMenuConfig) -> FinderAppRef? {
        if let terminal = config.terminal, resolvedURL(for: terminal) != nil {
            return terminal
        }
        return installedTerminals().first
    }
}
