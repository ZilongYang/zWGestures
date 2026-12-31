import AppKit
import Foundation

/// 主 App 与 Finder Sync 扩展之间的桥。
///
/// P0 实测的通道约束（docs/PLAN-2026-12-26.md §8）：
/// - 主 App → 扩展：`DistributedNotificationCenter` 可达，用来下发菜单配置与语言；
/// - 扩展 → 主 App：沙盒内发通知会被拦截，所以扩展用自定义 URL scheme
///   `zwgestures://finder-action?...` 回传动动作；`zwgestures://finder-config-request` 请求补发配置。
@MainActor
final class FinderMenuBridge {
    private let runner: FinderActionRunner
    private let configProvider: () -> (FinderMenuConfig, WGLanguage)
    private var observer: NSObjectProtocol?

    init(
        runner: FinderActionRunner,
        configProvider: @escaping () -> (FinderMenuConfig, WGLanguage)
    ) {
        self.runner = runner
        self.configProvider = configProvider
    }

    func start() {
        // 扩展理论上发不出通知，但保留这个监听以后万一有别的通道时不用改主 App。
        observer = DistributedNotificationCenter.default().addObserver(
            forName: FinderMenuWire.configRequestNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.broadcast()
            }
        }
        broadcast()
    }

    func stop() {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
        observer = nil
    }

    /// 把当前菜单配置 + 界面语言广播给正在运行的扩展。
    func broadcast() {
        let (config, language) = configProvider()
        let payload = FinderMenuSyncPayload(config: config, language: language.rawValue)
        guard let data = try? payload.encodedData(),
              let json = String(data: data, encoding: .utf8)
        else {
            Log.finder.error("无法编码访达菜单配置")
            return
        }
        DistributedNotificationCenter.default().postNotificationName(
            FinderMenuWire.configNotification,
            object: nil,
            userInfo: ["payload": json],
            deliverImmediately: true
        )
        Log.finder.notice("已广播访达菜单配置（\(config.enabledKnownIDs.count, privacy: .public) 项启用）")
    }

    /// 处理通过自定义 URL scheme 打开本 App 的请求。
    func handle(urls: [URL]) {
        Log.finder.notice("收到访达菜单 URL：\(urls.map(\.absoluteString).joined(separator: " "), privacy: .public)")
        var needsBroadcast = false
        for url in urls {
            if FinderMenuWire.isConfigRequest(url) {
                needsBroadcast = true
                continue
            }
            if let message = FinderMenuWire.actionMessage(from: url) {
                let (config, _) = configProvider()
                runner.perform(message, config: config)
            } else {
                Log.finder.warning("无法识别的访达菜单 URL：\(url.absoluteString, privacy: .public)")
            }
        }
        if needsBroadcast {
            broadcast()
        }
    }
}
