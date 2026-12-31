import Foundation
import Testing

@testable import ZWGCore

@MainActor
@Suite("访达菜单：设置编辑模型")
struct FinderMenuSettingsModelTests {
    @Test("默认状态无改动，行顺序与配置一致")
    func startsClean() {
        let model = FinderMenuSettingsModel(config: .default)
        #expect(!model.isDirty)
        #expect(model.rows.map(\.id) == FinderMenuItemID.defaultOrder)
        #expect(model.rows.allSatisfy { $0.enabled })
        #expect(model.terminal == FinderMenuConfig.systemTerminal)
    }

    @Test("开关单项、全部启用、全部禁用")
    func toggles() {
        let model = FinderMenuSettingsModel(config: .default)
        model.setEnabled(false, for: .copyPath)
        #expect(model.isDirty)
        #expect(model.rows.first(where: { $0.id == .copyPath })?.enabled == false)

        // 重复设成同一值不改变状态。
        model.markSaved()
        model.setEnabled(false, for: .copyPath)
        #expect(!model.isDirty)

        model.disableAll()
        #expect(model.rows.allSatisfy { !$0.enabled })
        model.enableAll()
        #expect(model.rows.allSatisfy { $0.enabled })
        #expect(model.isDirty) // 与最初保存的全启用相比，copyPath 的禁用已恢复但 loaded 还记着禁用
    }

    @Test("上移、下移、拖拽与边界")
    func reorders() {
        let model = FinderMenuSettingsModel(config: .default)
        #expect(!model.canMove(.newFile, by: -1))
        #expect(model.canMove(.newFile, by: 1))
        #expect(!model.canMove(.openInEditorOrTerminal, by: 1))

        model.move(.copyPath, by: -1)
        #expect(model.rows.map(\.id) == [.newFile, .copyPath, .newFolder, .openTerminalHere, .openInEditorOrTerminal])
        #expect(model.isDirty)

        model.move(.newFile, toKnownIndex: 3)
        #expect(model.rows.map(\.id) == [.copyPath, .newFolder, .openTerminalHere, .newFile, .openInEditorOrTerminal])

        model.moveToTop(.openInEditorOrTerminal)
        #expect(model.rows.first?.id == .openInEditorOrTerminal)
        model.moveToBottom(.openInEditorOrTerminal)
        #expect(model.rows.last?.id == .openInEditorOrTerminal)

        // 越界 / 原地移动不改变顺序。
        let before = model.rows
        model.move(.copyPath, by: -10)
        model.move(.copyPath, toKnownIndex: 99)
        model.move(.copyPath, toKnownIndex: 0)
        #expect(model.rows == before)
    }

    @Test("重置顺序恢复默认顺序，但保留各开关状态")
    func resetOrderKeepsEnabledState() {
        let model = FinderMenuSettingsModel(config: .default)
        model.setEnabled(false, for: .newFile)
        model.setEnabled(false, for: .openTerminalHere)
        model.moveToTop(.openInEditorOrTerminal)

        model.resetOrder()
        #expect(model.rows.map(\.id) == FinderMenuItemID.defaultOrder)
        #expect(model.rows.first(where: { $0.id == .newFile })?.enabled == false)
        #expect(model.rows.first(where: { $0.id == .openTerminalHere })?.enabled == false)
        #expect(model.rows.first(where: { $0.id == .copyPath })?.enabled == true)
    }

    @Test("未知 ID 原样保留，且不影响 5 个已知项的顺序操作")
    func preservesUnknownEntries() {
        var config = FinderMenuConfig.default
        config.items.insert(FinderMenuEntry(id: "futureItem", enabled: false), at: 2)
        let model = FinderMenuSettingsModel(config: config)
        #expect(model.rows.map(\.id) == FinderMenuItemID.defaultOrder)

        model.move(.copyPath, by: -1)
        #expect(model.editedConfig.items.contains { $0.id == "futureItem" && $0.enabled == false })
        // 未知项仍占着原来的绝对槽位（第 3 格）。
        #expect(model.editedConfig.items[2].id == "futureItem")
        #expect(model.rows.map(\.id) == [.newFile, .copyPath, .newFolder, .openTerminalHere, .openInEditorOrTerminal])

        model.resetOrder()
        #expect(model.editedConfig.items.contains { $0.id == "futureItem" })
        #expect(model.rows.map(\.id) == FinderMenuItemID.defaultOrder)
    }

    @Test("编辑器与终端可修改，revert 还原，markSaved 清掉脏标记")
    func toolsAndRevert() {
        let model = FinderMenuSettingsModel(config: .default)
        let editor = FinderAppRef(name: "VS Code", path: "/Applications/Visual Studio Code.app", bundleId: "com.microsoft.VSCode")
        model.setEditor(editor)
        #expect(model.isDirty)
        #expect(model.editedConfig.editor == editor)

        model.setTerminal(nil)
        #expect(model.editedConfig.terminal == nil)

        model.revert()
        #expect(!model.isDirty)
        #expect(model.editor == nil)
        #expect(model.terminal == FinderMenuConfig.systemTerminal)

        model.setEditor(editor)
        model.markSaved()
        #expect(!model.isDirty)
        #expect(model.editedConfig.editor == editor)

        model.load(config: .default)
        #expect(!model.isDirty)
        #expect(model.editor == nil)
    }
}
