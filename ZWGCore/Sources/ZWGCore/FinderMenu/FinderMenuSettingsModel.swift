import Combine
import Foundation

/// 「访达菜单」设置页的编辑状态。
///
/// 与 `PreferencesModel` 同一套路：编辑的是副本，`isDirty` 决定保存按钮是否可用；保存动作由
/// `SettingsCoordinator` 落盘并广播给扩展。规则全部放在这里，`swift test` 可覆盖。
@MainActor
public final class FinderMenuSettingsModel: ObservableObject {
    /// 菜单布局的一行（只暴露本版本认识的 5 项；未知 ID 在内部 `entries` 里原样保留）。
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: FinderMenuItemID
        public let enabled: Bool

        public init(id: FinderMenuItemID, enabled: Bool) {
            self.id = id
            self.enabled = enabled
        }
    }

    @Published public private(set) var entries: [FinderMenuEntry]
    @Published public var editor: FinderAppRef?
    @Published public var terminal: FinderAppRef?

    /// 最近一次载入或保存的配置。比较它得出 `isDirty`。
    private var loaded: FinderMenuConfig

    public init(config: FinderMenuConfig) {
        let normalized = FinderMenuConfig(
            version: config.version,
            items: config.items,
            editor: config.editor,
            terminal: config.terminal,
            newFileTypes: config.newFileTypes
        )
        entries = normalized.items
        editor = normalized.editor
        terminal = normalized.terminal
        loaded = normalized
    }

    public func load(config: FinderMenuConfig) {
        let normalized = FinderMenuConfig(
            version: config.version,
            items: config.items,
            editor: config.editor,
            terminal: config.terminal,
            newFileTypes: config.newFileTypes
        )
        entries = normalized.items
        editor = normalized.editor
        terminal = normalized.terminal
        loaded = normalized
    }

    public var rows: [Row] {
        entries.compactMap { entry in
            entry.knownID.map { Row(id: $0, enabled: entry.enabled) }
        }
    }

    public var editedConfig: FinderMenuConfig {
        var result = loaded
        result.items = entries
        result.editor = editor
        result.terminal = terminal
        return result
    }

    public var isDirty: Bool { editedConfig != loaded }

    public func markSaved() {
        loaded = editedConfig
    }

    public func revert() {
        load(config: loaded)
    }

    // MARK: - 开关

    public func setEnabled(_ enabled: Bool, for id: FinderMenuItemID) {
        guard let index = entries.firstIndex(where: { $0.knownID == id }),
              entries[index].enabled != enabled
        else { return }
        entries[index].enabled = enabled
    }

    public func enableAll() {
        for index in entries.indices where entries[index].knownID != nil {
            entries[index].enabled = true
        }
    }

    public func disableAll() {
        for index in entries.indices where entries[index].knownID != nil {
            entries[index].enabled = false
        }
    }

    // MARK: - 顺序

    public func canMove(_ id: FinderMenuItemID, by offset: Int) -> Bool {
        guard let current = rows.firstIndex(where: { $0.id == id }) else { return false }
        let target = current + offset
        return target >= 0 && target < rows.count
    }

    public func move(_ id: FinderMenuItemID, by offset: Int) {
        guard let current = rows.firstIndex(where: { $0.id == id }) else { return }
        move(id, toKnownIndex: current + offset)
    }

    public func moveToTop(_ id: FinderMenuItemID) {
        move(id, toKnownIndex: 0)
    }

    public func moveToBottom(_ id: FinderMenuItemID) {
        move(id, toKnownIndex: max(rows.count - 1, 0))
    }

    /// 把某个已知项拖到已知项序列的第 `target` 位。未知 ID 占的绝对槽位保持不动。
    public func move(_ id: FinderMenuItemID, toKnownIndex target: Int) {
        let knownIndices = entries.indices.filter { entries[$0].knownID != nil }
        guard let source = knownIndices.firstIndex(where: { entries[$0].knownID == id }),
              target >= 0, target < knownIndices.count, source != target
        else { return }

        var knownEntries = knownIndices.map { entries[$0] }
        let moved = knownEntries.remove(at: source)
        knownEntries.insert(moved, at: target)
        for (slot, entry) in zip(knownIndices, knownEntries) {
            entries[slot] = entry
        }
    }

    /// 恢复出厂顺序（5 项按图 2 顺序），保留每项当前的开关状态；未知 ID 原样保留。
    public func resetOrder() {
        let enabledByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.enabled) })
        let knownSlots = entries.indices.filter { entries[$0].knownID != nil }
        guard knownSlots.count == FinderMenuItemID.defaultOrder.count else {
            entries = FinderMenuItemID.defaultOrder.map {
                FinderMenuEntry(id: $0, enabled: enabledByID[$0] ?? true)
            } + entries.filter { $0.knownID == nil }
            return
        }
        let fresh = FinderMenuItemID.defaultOrder.map {
            FinderMenuEntry(id: $0, enabled: enabledByID[$0] ?? true)
        }
        for (slot, entry) in zip(knownSlots, fresh) {
            entries[slot] = entry
        }
    }

    // MARK: - 工具设置

    public func setEditor(_ ref: FinderAppRef?) {
        editor = ref
    }

    public func setTerminal(_ ref: FinderAppRef?) {
        terminal = ref
    }
}
