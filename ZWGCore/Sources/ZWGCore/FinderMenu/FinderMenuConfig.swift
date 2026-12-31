import Foundation

/// 访达右键菜单里的一个项目。原始值同时是 `finder.json` 与扩展侧的稳定 ID。
///
/// 这个文件会被同时编译进主 App 和 Finder Sync 扩展（见 `project.yml`），所以**只依赖
/// Foundation**，不要往这里引 `L10n` 或 AppKit —— 扩展拿到的只是配置与一个语言标记，
/// 菜单标题由扩展自己那张小表决定。
public enum FinderMenuItemID: String, Codable, Sendable, CaseIterable {
    case newFile
    case newFolder
    case copyPath
    case openTerminalHere
    case openInEditorOrTerminal

    /// 出厂顺序，与批准的方案（图 2 红框）一致。
    public static let defaultOrder: [FinderMenuItemID] = [
        .newFile,
        .newFolder,
        .copyPath,
        .openTerminalHere,
        .openInEditorOrTerminal,
    ]
}

/// 菜单动作要用的外部应用（终端 / 编辑器）。
public struct FinderAppRef: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    public var bundleId: String?

    public init(name: String, path: String, bundleId: String? = nil) {
        self.name = name
        self.path = path
        self.bundleId = bundleId
    }

    private enum CodingKeys: String, CodingKey {
        case name = "Name"
        case path = "Path"
        case bundleId = "BundleId"
    }
}

/// 配置里的一行。`id` 用字符串是为了让未知 ID 也能原样保留（向前兼容）。
public struct FinderMenuEntry: Codable, Equatable, Sendable {
    public var id: String
    public var enabled: Bool

    public init(id: String, enabled: Bool = true) {
        self.id = id
        self.enabled = enabled
    }

    public init(id: FinderMenuItemID, enabled: Bool = true) {
        self.id = id.rawValue
        self.enabled = enabled
    }

    public var knownID: FinderMenuItemID? {
        FinderMenuItemID(rawValue: id)
    }

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case enabled = "Enabled"
    }
}

/// 访达右键菜单的配置，独立存放在 `finder.json`（不动兼容 WGestures 格式的
/// `config.json` / `prefs.json`）。
public struct FinderMenuConfig: Equatable, Sendable {
    public static let currentVersion = 1
    public static let defaultNewFileTypes = ["txt", "md", "csv"]

    public var version: Int
    /// 顺序即右键菜单中的显示顺序；可能包含本版本不认识的 ID。
    public var items: [FinderMenuEntry]
    public var editor: FinderAppRef?
    public var terminal: FinderAppRef?
    /// 「新建文件」子菜单的文件类型（不带点）。
    public var newFileTypes: [String]

    public init(
        version: Int = FinderMenuConfig.currentVersion,
        items: [FinderMenuEntry] = FinderMenuItemID.defaultOrder.map { FinderMenuEntry(id: $0) },
        editor: FinderAppRef? = nil,
        terminal: FinderAppRef? = FinderMenuConfig.systemTerminal,
        newFileTypes: [String] = FinderMenuConfig.defaultNewFileTypes
    ) {
        self.version = version
        self.items = FinderMenuConfig.normalized(items)
        self.editor = editor
        self.terminal = terminal
        self.newFileTypes = newFileTypes
    }

    /// 出厂默认：5 项全启用、顺序同方案；终端默认系统「终端」，编辑器自动检测（`nil`）。
    public static let `default` = FinderMenuConfig()

    /// 系统自带的终端，作为默认终端。
    public static let systemTerminal = FinderAppRef(
        name: "Terminal",
        path: "/System/Applications/Utilities/Terminal.app",
        bundleId: "com.apple.Terminal"
    )

    /// 本版本认识的菜单项（按当前顺序）。未知 ID 不出现在界面上，但原样保留在 `items` 里。
    public var knownEntries: [FinderMenuEntry] {
        items.filter { $0.knownID != nil }
    }

    /// 启用的、且本版本认识的菜单项，按顺序排列 —— 扩展据此构建右键菜单。
    public var enabledKnownIDs: [FinderMenuItemID] {
        items.compactMap { entry in
            guard entry.enabled else { return nil }
            return entry.knownID
        }
    }

    public mutating func setEnabled(_ enabled: Bool, for id: FinderMenuItemID) {
        guard let index = items.firstIndex(where: { $0.knownID == id }) else { return }
        items[index].enabled = enabled
    }

    /// 补齐缺少的已知项、去掉重复 ID；未知 ID 原样保留。
    static func normalized(_ entries: [FinderMenuEntry]) -> [FinderMenuEntry] {
        var seen = Set<String>()
        var result: [FinderMenuEntry] = []
        for entry in entries where !entry.id.isEmpty {
            guard seen.insert(entry.id).inserted else { continue }
            result.append(entry)
        }
        for id in FinderMenuItemID.defaultOrder where !seen.contains(id.rawValue) {
            result.append(FinderMenuEntry(id: id, enabled: true))
        }
        return result
    }

    // MARK: - JSON

    public static func decode(_ data: Data) throws -> FinderMenuConfig {
        try JSONDecoder().decode(FinderMenuConfig.self, from: FinderMenuConfigCodec.stripByteOrderMark(data))
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - Codable（缺键回落到默认值，保持向前兼容）

extension FinderMenuConfig: Codable {
    private enum CodingKeys: String, CodingKey {
        case version = "Version"
        case items = "Items"
        case editor = "Editor"
        case terminal = "Terminal"
        case newFileTypes = "NewFileTypes"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = FinderMenuConfig.default
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? defaults.version
        let decodedItems = try container.decodeIfPresent([FinderMenuEntry].self, forKey: .items)
        items = FinderMenuConfig.normalized(decodedItems ?? defaults.items)
        editor = try container.decodeIfPresent(FinderAppRef.self, forKey: .editor)
        terminal = try container.decodeIfPresent(FinderAppRef.self, forKey: .terminal)
            ?? defaults.terminal
        let types = try container.decodeIfPresent([String].self, forKey: .newFileTypes)
            ?? defaults.newFileTypes
        newFileTypes = types.isEmpty ? defaults.newFileTypes : types
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(items, forKey: .items)
        try container.encodeIfPresent(editor, forKey: .editor)
        try container.encodeIfPresent(terminal, forKey: .terminal)
        try container.encode(newFileTypes, forKey: .newFileTypes)
    }
}

/// 主 App 广播给扩展的载荷：菜单配置 + 当前界面语言。
public struct FinderMenuSyncPayload: Codable, Equatable, Sendable {
    public var config: FinderMenuConfig
    /// `WGLanguage` 的原始值（`zh-Hans` / `en`）；扩展不引入 L10n，只按这个选标题。
    public var language: String

    public init(config: FinderMenuConfig, language: String) {
        self.config = config
        self.language = language
    }

    public func encodedData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> FinderMenuSyncPayload? {
        try? JSONDecoder().decode(FinderMenuSyncPayload.self, from: data)
    }
}

/// 扩展点击菜单后回传给主 App 的动作消息。
public struct FinderActionMessage: Codable, Equatable, Sendable {
    public var itemID: String
    public var selectedPaths: [String]
    public var targetedDirectoryPath: String
    public var optionHeld: Bool
    /// 「新建文件」子菜单选的具体类型（`txt` / `md` / `csv`）。
    public var newFileExtension: String?

    public init(
        itemID: String,
        selectedPaths: [String],
        targetedDirectoryPath: String,
        optionHeld: Bool = false,
        newFileExtension: String? = nil
    ) {
        self.itemID = itemID
        self.selectedPaths = selectedPaths
        self.targetedDirectoryPath = targetedDirectoryPath
        self.optionHeld = optionHeld
        self.newFileExtension = newFileExtension
    }
}

/// 主 App 与扩展之间的 URL scheme 契约。
///
/// 扩展发 `DistributedNotificationCenter` 会被沙盒拦截（P0 实测），所以**扩展 → 主 App** 走
/// `zwgestures://finder-action?payload=<base64url>`；反过来**主 App → 扩展**的配置通知可以用
/// `DistributedNotificationCenter`（P0 实测可达）。
public enum FinderMenuWire {
    public static let urlScheme = "zwgestures"
    public static let actionHost = "finder-action"
    public static let configRequestHost = "finder-config-request"

    public static let configNotification = Notification.Name(
        "io.github.zilongyang.zwgestures.finder-menu.config"
    )
    public static let configRequestNotification = Notification.Name(
        "io.github.zilongyang.zwgestures.finder-menu.config-request"
    )

    /// 扩展缓存配置用的 UserDefaults 键（扩展容器内）。
    public static let cacheKey = "FinderMenuSyncPayload"

    public static func actionURL(for message: FinderActionMessage) -> URL? {
        guard let data = try? JSONEncoder().encode(message) else { return nil }
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = actionHost
        components.queryItems = [URLQueryItem(name: "payload", value: base64URLEncode(data))]
        return components.url
    }

    public static func actionMessage(from url: URL) -> FinderActionMessage? {
        guard url.scheme == urlScheme, url.host == actionHost,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let payload = components.queryItems?.first(where: { $0.name == "payload" })?.value,
              let data = base64URLDecode(payload)
        else { return nil }
        return try? JSONDecoder().decode(FinderActionMessage.self, from: data)
    }

    public static var configRequestURL: URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = configRequestHost
        return components.url!
    }

    public static func isConfigRequest(_ url: URL) -> Bool {
        url.scheme == urlScheme && url.host == configRequestHost
    }

    // MARK: - base64url

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ string: String) -> Data? {
        var value = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 {
            value += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: value)
    }
}

/// 与 `WGConfigCodec.stripByteOrderMark` 相同的 BOM 容错；这里独立一份，保证扩展只编这一个文件。
enum FinderMenuConfigCodec {
    static func stripByteOrderMark(_ data: Data) -> Data {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        guard data.count >= 3, Array(data.prefix(3)) == bom else { return data }
        return data.dropFirst(3)
    }
}
