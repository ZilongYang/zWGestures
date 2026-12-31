import Foundation
import Testing

@testable import ZWGCore

@Suite("访达菜单：finder.json 存储与备份")
struct ConfigStoreFinderMenuTests {
    private func makeStore() throws -> ConfigStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zwg-finder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return ConfigStore(directory: directory)
    }

    @Test("没有文件时返回出厂默认，不创建文件")
    func missingFileReturnsDefault() throws {
        let store = try makeStore()
        #expect(store.loadFinderMenu() == .default)
        #expect(!FileManager.default.fileExists(atPath: store.finderMenuURL.path))
    }

    @Test("保存后能读回；再保存会先备份上一份到 Backups/finder-*.json")
    func savesAndBacksUp() throws {
        let store = try makeStore()
        var first = FinderMenuConfig.default
        first.setEnabled(false, for: .newFolder)
        try store.saveFinderMenu(first)
        #expect(store.backups(for: "finder").isEmpty)

        var second = first
        second.setEnabled(true, for: .newFolder)
        try store.saveFinderMenu(second)

        #expect(store.loadFinderMenu() == second)
        let backups = store.backups(for: "finder")
        #expect(backups.count == 1)
        let restored = try FinderMenuConfig.decode(try Data(contentsOf: try #require(backups.first)))
        #expect(restored == first)
        #expect(FileManager.default.fileExists(atPath: store.finderMenuURL.path))
    }

    @Test("损坏的 finder.json 回落默认值，不抛错")
    func corruptedFileFallsBackToDefault() throws {
        let store = try makeStore()
        try Data("{ not json".utf8).write(to: store.finderMenuURL)
        #expect(store.loadFinderMenu() == .default)
    }

    @Test("保存 finder.json 不碰 config.json / prefs.json")
    func doesNotTouchOtherFiles() throws {
        let store = try makeStore()
        try store.saveFinderMenu(.default)
        #expect(!FileManager.default.fileExists(atPath: store.configURL.path))
        #expect(!FileManager.default.fileExists(atPath: store.preferencesURL.path))
    }
}
