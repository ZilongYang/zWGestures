import AppKit
import Combine
import Foundation

/// 查看 / 启用内嵌 Finder Sync 扩展并跳转到系统设置。
///
/// 主 App 没有沙盒，可以直接调用 `/usr/bin/pluginkit`（P0 实测 `pluginkit -e use -i` 足以启用）。
@MainActor
final class FinderExtensionController: ObservableObject {
    static let extensionBundleID = "io.github.zilongyang.zwgestures.FinderSync"
    static let extensionDisplayName = "zWGesturesFinder.appex"

    enum Status: Equatable {
        case enabled
        case disabled
        case notRegistered
        case unknown
    }

    @Published private(set) var status: Status = .unknown

    @discardableResult
    func refresh() -> Status {
        guard let output = runPluginkit(["-m", "-i", Self.extensionBundleID]) else {
            status = .unknown
            return status
        }
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("(") }
        if lines.isEmpty {
            status = .notRegistered
        } else if lines.contains(where: { $0.hasPrefix("+") }) {
            status = .enabled
        } else {
            status = .disabled
        }
        return status
    }

    /// 先尝试注册（若还没注册）再启用；返回最终是否已启用。
    @discardableResult
    func enable() -> Bool {
        if refresh() == .enabled { return true }
        if status == .notRegistered, let appex = bundledExtensionURL() {
            _ = runPluginkit(["-a", appex.path])
        }
        _ = runPluginkit(["-e", "use", "-i", Self.extensionBundleID])
        return refresh() == .enabled
    }

    /// 打开「系统设置 › 登录项与扩展」。
    func openSystemSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.FinderSync",
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    private func bundledExtensionURL() -> URL? {
        let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent(Self.extensionDisplayName)
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private func runPluginkit(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
        process.arguments = arguments
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        do {
            try process.run()
            let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
            _ = errorPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                Log.finder.debug("pluginkit \(arguments.joined(separator: " "), privacy: .public) 退出码 \(process.terminationStatus, privacy: .public)")
                return nil
            }
            return String(data: output, encoding: .utf8) ?? ""
        } catch {
            Log.finder.error("pluginkit 无法启动：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
