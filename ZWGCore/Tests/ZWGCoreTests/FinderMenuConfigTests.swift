import Foundation
import Testing

@testable import ZWGCore

@Suite("访达菜单：配置模型与编解码")
struct FinderMenuConfigTests {
    @Test("出厂默认是 5 项全启用，顺序同图 2 红框")
    func defaultConfigMatchesTheApprovedOrder() {
        let config = FinderMenuConfig.default
        #expect(config.items.map(\.knownID) == FinderMenuItemID.defaultOrder)
        #expect(config.items.allSatisfy { $0.enabled })
        #expect(config.enabledKnownIDs == [
            .newFile, .newFolder, .copyPath, .openTerminalHere, .openInEditorOrTerminal,
        ])
        #expect(config.editor == nil)
        #expect(config.terminal?.bundleId == "com.apple.Terminal")
        #expect(config.newFileTypes == ["txt", "md", "csv"])
    }

    @Test("编码 → 解码往返不丢字段")
    func roundTripsLosslessly() throws {
        var config = FinderMenuConfig.default
        config.editor = FinderAppRef(
            name: "Visual Studio Code",
            path: "/Applications/Visual Studio Code.app",
            bundleId: "com.microsoft.VSCode"
        )
        config.setEnabled(false, for: .newFolder)
        config.items.swapAt(0, 2)

        let data = try config.encodedData()
        let reloaded = try FinderMenuConfig.decode(data)
        #expect(reloaded == config)
    }

    @Test("JSON 键名是 Version / Items / Editor / Terminal / NewFileTypes，条目是 Id / Enabled")
    func usesStableJSONKeys() throws {
        let data = try FinderMenuConfig.default.encodedData()
        let json = try #require(String(data: data, encoding: .utf8))
        for key in ["\"Version\"", "\"Items\"", "\"Id\"", "\"Enabled\"", "\"Terminal\"", "\"NewFileTypes\""] {
            #expect(json.contains(key), "缺少键 \(key)")
        }
        #expect(json.contains("\"Path\""))
        #expect(json.contains("\"BundleId\""))
    }

    @Test("缺键回落到默认值，缺的已知项补齐、重复项去掉")
    func decodesMissingKeysWithDefaults() throws {
        let json = """
        {
          "Items": [
            { "Id": "copyPath", "Enabled": false },
            { "Id": "copyPath", "Enabled": true },
            { "Id": "someFutureItem", "Enabled": false }
          ]
        }
        """
        let config = try FinderMenuConfig.decode(Data(json.utf8))
        #expect(config.version == FinderMenuConfig.currentVersion)
        // 重复的 copyPath 只保留第一条（禁用），未知项原样保留在数组里。
        #expect(config.knownEntries.first?.knownID == .copyPath)
        #expect(config.knownEntries.first?.enabled == false)
        #expect(config.knownEntries.count == 5)
        #expect(config.items.contains { $0.id == "someFutureItem" && $0.enabled == false })
        // 缺失的 4 项补在末尾且默认启用。
        #expect(config.knownEntries.dropFirst().compactMap(\.knownID) == [
            .newFile, .newFolder, .openTerminalHere, .openInEditorOrTerminal,
        ])
        #expect(config.enabledKnownIDs == [.newFile, .newFolder, .openTerminalHere, .openInEditorOrTerminal])
        // 缺 Editor/Terminal/NewFileTypes 时用默认。
        #expect(config.editor == nil)
        #expect(config.terminal == FinderMenuConfig.systemTerminal)
        #expect(config.newFileTypes == FinderMenuConfig.defaultNewFileTypes)
    }

    @Test("能容忍 UTF-8 BOM")
    func toleratesBOM() throws {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(try FinderMenuConfig.default.encodedData())
        let decoded = try FinderMenuConfig.decode(data)
        #expect(decoded == FinderMenuConfig.default)
    }

    @Test("同步载荷与动作 URL 契约往返一致")
    func syncPayloadAndActionURLRoundTrip() throws {
        var config = FinderMenuConfig.default
        config.setEnabled(false, for: .copyPath)
        let payload = FinderMenuSyncPayload(config: config, language: "zh-Hans")
        let decoded = try #require(FinderMenuSyncPayload.decode(try payload.encodedData()))
        #expect(decoded == payload)

        let message = FinderActionMessage(
            itemID: FinderMenuItemID.newFile.rawValue,
            selectedPaths: ["/Users/a/文档/测试 文件.txt", "/Users/a/第二项"],
            targetedDirectoryPath: "/Users/a/文档",
            optionHeld: true,
            newFileExtension: "md"
        )
        let url = try #require(FinderMenuWire.actionURL(for: message))
        #expect(url.scheme == "zwgestures")
        #expect(url.host == "finder-action")
        #expect(FinderMenuWire.actionMessage(from: url) == message)

        #expect(FinderMenuWire.isConfigRequest(FinderMenuWire.configRequestURL))
        #expect(FinderMenuWire.actionMessage(from: FinderMenuWire.configRequestURL) == nil)
    }

    @Test("非法动作 URL 不会解出消息")
    func rejectsMalformedURLs() {
        #expect(FinderMenuWire.actionMessage(from: URL(string: "https://example.com")!) == nil)
        #expect(FinderMenuWire.actionMessage(from: URL(string: "zwgestures://finder-action")!) == nil)
        #expect(FinderMenuWire.actionMessage(from: URL(string: "zwgestures://finder-action?payload=!!!" )!) == nil)
    }
}
