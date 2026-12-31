import Cocoa
import CoreGraphics
import FinderSync
import os

/// 扩展里只维护 5 个菜单项与常见文件类型的中英标题；主 App 的 L10n 整套不编进扩展。
private enum FinderExtensionText {
    static func title(for id: FinderMenuItemID, language: String) -> String {
        let zh = language.lowercased().hasPrefix("zh")
        switch id {
        case .newFile: return zh ? "新建文件" : "New File"
        case .newFolder: return zh ? "新建文件夹" : "New Folder"
        case .copyPath: return zh ? "复制路径" : "Copy Path"
        case .openTerminalHere: return zh ? "在此处打开终端" : "Open Terminal Here"
        case .openInEditorOrTerminal: return zh ? "在编辑器 / 终端中打开" : "Open in Editor / Terminal"
        }
    }

    static func fileTypeTitle(_ fileExtension: String, language: String) -> String {
        let zh = language.lowercased().hasPrefix("zh")
        switch fileExtension.lowercased() {
        case "txt":
            return zh ? "文本文件 (.txt)" : "Text File (.txt)"
        case "md":
            return zh ? "Markdown 文件 (.md)" : "Markdown (.md)"
        case "csv":
            return zh ? "CSV 文件 (.csv)" : "CSV (.csv)"
        default:
            let upper = fileExtension.uppercased()
            return zh ? "\(upper) 文件" : "\(upper) File"
        }
    }
}

/// 菜单图标：彩色圆角方块 + 白色 SF Symbol。
///
/// 之前直接用 `NSImage(systemSymbolName:)`（模板图）交给 Finder，Finder 在暗色菜单里把它画成了
/// 黑色轮廓，和暗色背景几乎融在一起（子龙 2026-12-26 反馈「配色不是暗黑版」）。改成自己渲染的
/// 非模板彩色图标后，菜单项在浅色/暗色菜单里都是同样的彩色方块，与闪电右键的观感一致。
private enum FinderExtensionIcon {
    static func image(for id: FinderMenuItemID, size: CGFloat = 22) -> NSImage {
        switch id {
        case .newFile:
            return make(background: NSColor(srgbRed: 0.16, green: 0.72, blue: 0.32, alpha: 1),
                        symbolName: "doc.badge.plus", size: size)
        case .newFolder:
            return make(background: NSColor(srgbRed: 0.10, green: 0.62, blue: 0.78, alpha: 1),
                        symbolName: "folder.badge.plus", size: size)
        case .copyPath:
            return make(background: NSColor(srgbRed: 0.96, green: 0.52, blue: 0.13, alpha: 1),
                        symbolName: "doc.on.doc", size: size)
        case .openTerminalHere:
            return make(background: NSColor(srgbRed: 0.39, green: 0.36, blue: 0.90, alpha: 1),
                        symbolName: "apple.terminal", size: size)
        case .openInEditorOrTerminal:
            return make(background: NSColor(srgbRed: 0.16, green: 0.45, blue: 0.96, alpha: 1),
                        symbolName: "arrow.up.forward.app", size: size)
        }
    }

    static func fileTypeImage(_ fileExtension: String, size: CGFloat = 18) -> NSImage {
        let color: NSColor
        switch fileExtension.lowercased() {
        case "txt": color = NSColor(srgbRed: 0.16, green: 0.45, blue: 0.96, alpha: 1)
        case "md": color = NSColor(srgbRed: 0.55, green: 0.32, blue: 0.90, alpha: 1)
        case "csv": color = NSColor(srgbRed: 0.16, green: 0.72, blue: 0.42, alpha: 1)
        default: color = NSColor(srgbRed: 0.45, green: 0.47, blue: 0.52, alpha: 1)
        }
        return make(background: color, symbolName: "doc.text", size: size)
    }

    private static func make(background: NSColor, symbolName: String, size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(
                roundedRect: rect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: size * 0.23,
                yRadius: size * 0.23
            )
            background.setFill()
            path.fill()

            let config = NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            if let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil),
               let symbol = base.withSymbolConfiguration(config) {
                let symbolSize = symbol.size
                let origin = NSPoint(
                    x: rect.midX - symbolSize.width / 2,
                    y: rect.midY - symbolSize.height / 2
                )
                symbol.draw(in: NSRect(origin: origin, size: symbolSize))
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// Finder 会把菜单复制到自己的进程里展示，只保留标题 / action / image / enabled / tag：
/// `representedObject` 和 `identifier` 都会被丢掉（macOS 的已知行为；Nextcloud 的 FinderSync
/// 实现也记录过同一问题，见 nextcloud/desktop PR #10528）。所以菜单命令一律用 `tag` 传递：
/// 顶层项用 1–5 的固定编号，新建文件子菜单用 100 + 类型下标。
private enum FinderMenuTag {
    static let newFileTypeBase = 100

    static func topLevel(_ id: FinderMenuItemID) -> Int {
        switch id {
        case .newFile: 1
        case .newFolder: 2
        case .copyPath: 3
        case .openTerminalHere: 4
        case .openInEditorOrTerminal: 5
        }
    }

    static func itemID(fromTag tag: Int) -> FinderMenuItemID? {
        switch tag {
        case 2: .newFolder
        case 3: .copyPath
        case 4: .openTerminalHere
        case 5: .openInEditorOrTerminal
        default: nil
        }
    }
}

/// 扩展进程内的配置缓存（沙盒容器里的 `UserDefaults` 持久化）。
///
/// 通知可能从任意线程投递，`menu(for:)` 在主线程读，所以用锁保护；`@unchecked Sendable`
/// 在这里是安全的：唯一可变状态是 `payload`，读写都在锁内。
private final class FinderMenuCache: @unchecked Sendable {
    static let shared = FinderMenuCache()

    private let lock = NSLock()
    private var payload: FinderMenuSyncPayload

    private init() {
        if let data = UserDefaults.standard.data(forKey: FinderMenuWire.cacheKey),
           let cached = FinderMenuSyncPayload.decode(data) {
            payload = cached
        } else {
            payload = FinderMenuSyncPayload(config: .default, language: Self.preferredLanguage)
        }
    }

    private static var preferredLanguage: String {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? "zh-Hans" : "en"
    }

    var current: FinderMenuSyncPayload {
        lock.withLock { payload }
    }

    func update(_ newValue: FinderMenuSyncPayload) {
        lock.withLock { payload = newValue }
        if let data = try? newValue.encodedData() {
            UserDefaults.standard.set(data, forKey: FinderMenuWire.cacheKey)
        }
    }
}

final class FinderSyncExtension: FIFinderSync {
    private let logger = Logger(subsystem: "io.github.zilongyang.zwgestures", category: "finder-extension")
    private var configObserver: NSObjectProtocol?

    override init() {
        super.init()
        // 观察真实目录。"/" 会被 FinderSync 静默拒绝（P0/外部实测），所以覆盖 /Users、/Applications、/Volumes。
        FIFinderSyncController.default().directoryURLs = [
            URL(fileURLWithPath: "/Users"),
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/Volumes"),
        ]

        configObserver = DistributedNotificationCenter.default().addObserver(
            forName: FinderMenuWire.configNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let json = note.userInfo?["payload"] as? String,
                  let data = json.data(using: .utf8),
                  let payload = FinderMenuSyncPayload.decode(data)
            else { return }
            FinderMenuCache.shared.update(payload)
            Logger(subsystem: "io.github.zilongyang.zwgestures", category: "finder-extension")
                .notice("已更新菜单配置：\(payload.config.enabledKnownIDs.count, privacy: .public) 项启用，语言 \(payload.language, privacy: .public)")
        }

        // 沙盒里发不出通知（P0 实测被拦截），用 URL scheme 请主 App 把最新配置广播过来。
        NSWorkspace.shared.open(FinderMenuWire.configRequestURL)
        logger.notice("访达扩展已启动")
    }

    deinit {
        if let configObserver {
            DistributedNotificationCenter.default().removeObserver(configObserver)
        }
    }

    nonisolated override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "")
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer:
            break
        default:
            return menu
        }

        let payload = FinderMenuCache.shared.current
        let language = payload.language
        let types = (payload.config.newFileTypes.isEmpty
            ? FinderMenuConfig.defaultNewFileTypes
            : payload.config.newFileTypes)
            .map { FinderActionPlanner.normalizedFileExtension($0, fallback: "txt") }
        let selection = (FIFinderSyncController.default().selectedItemURLs() ?? []).map { url -> FinderSelectionKind in
            guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey]),
                  let isDirectory = values.isDirectory
            else { return .unknown }
            return isDirectory ? .folder : .file
        }
        let visibleItems = FinderActionPlanner.visibleMenuItems(
            enabled: payload.config.enabledKnownIDs,
            selection: selection
        )

        for id in visibleItems {
            let title = FinderExtensionText.title(for: id, language: language)
            if id == .newFile {
                let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                parent.tag = FinderMenuTag.topLevel(id)
                parent.image = FinderExtensionIcon.image(for: id)
                let submenu = NSMenu(title: title)
                for (index, fileExtension) in types.enumerated() {
                    let item = NSMenuItem(
                        title: FinderExtensionText.fileTypeTitle(fileExtension, language: language),
                        action: #selector(newFileTypeClicked(_:)),
                        keyEquivalent: ""
                    )
                    item.target = self
                    item.tag = FinderMenuTag.newFileTypeBase + index
                    item.image = FinderExtensionIcon.fileTypeImage(fileExtension)
                    submenu.addItem(item)
                }
                parent.submenu = submenu
                menu.addItem(parent)
            } else {
                let item = NSMenuItem(
                    title: title,
                    action: #selector(menuItemClicked(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = FinderMenuTag.topLevel(id)
                item.image = FinderExtensionIcon.image(for: id)
                menu.addItem(item)
            }
        }
        return menu
    }

    // MARK: - Actions

    @objc private func menuItemClicked(_ sender: NSMenuItem) {
        guard let id = FinderMenuTag.itemID(fromTag: sender.tag) else {
            logger.error("收到未知的访达菜单 tag：\(sender.tag, privacy: .public)")
            return
        }
        logger.notice("点击访达菜单项 \(id.rawValue, privacy: .public)")
        sendAction(itemID: id.rawValue, newFileExtension: nil)
    }

    @objc private func newFileTypeClicked(_ sender: NSMenuItem) {
        let index = sender.tag - FinderMenuTag.newFileTypeBase
        let payload = FinderMenuCache.shared.current
        let types = (payload.config.newFileTypes.isEmpty
            ? FinderMenuConfig.defaultNewFileTypes
            : payload.config.newFileTypes)
            .map { FinderActionPlanner.normalizedFileExtension($0, fallback: "txt") }
        guard index >= 0, index < types.count else {
            logger.error("新建文件子菜单 tag 越界：\(sender.tag, privacy: .public)")
            return
        }
        let fileExtension = types[index]
        logger.notice("点击新建文件：\(fileExtension, privacy: .public)")
        sendAction(itemID: FinderMenuItemID.newFile.rawValue, newFileExtension: fileExtension)
    }

    private func sendAction(itemID: String, newFileExtension: String?) {
        let controller = FIFinderSyncController.default()
        let selectedPaths = (controller.selectedItemURLs() ?? []).map(\.path)
        let targetedDirectoryPath = controller.targetedURL()?.path ?? ""
        // 扩展进程里没有自己的 NSApp 事件；用系统当前修饰键状态判断 Option（两种来源任一命中即可）。
        let optionHeld = NSEvent.modifierFlags.contains(.option)
            || CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)

        let message = FinderActionMessage(
            itemID: itemID,
            selectedPaths: selectedPaths,
            targetedDirectoryPath: targetedDirectoryPath,
            optionHeld: optionHeld,
            newFileExtension: newFileExtension
        )
        guard let url = FinderMenuWire.actionURL(for: message) else {
            logger.error("无法构造访达动作 URL")
            return
        }
        logger.notice("回传访达动作 \(itemID, privacy: .public)（选中 \(selectedPaths.count, privacy: .public) 项）")
        NSWorkspace.shared.open(url)
    }
}
