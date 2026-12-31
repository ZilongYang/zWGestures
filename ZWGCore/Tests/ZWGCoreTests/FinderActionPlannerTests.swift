import Foundation
import Testing

@testable import ZWGCore

@Suite("访达菜单：动作规划")
struct FinderActionPlannerTests {
    private func isDirectory(_ path: String) -> Bool {
        path.hasSuffix("Folder") || path.hasSuffix("/build") || path.hasSuffix("/项目")
    }

    @Test("目标目录：选中文件夹进它内部；选中文件用当前目录；空白处用当前目录")
    func destinationDirectory() {
        let folder = "/Users/a/项目Folder"
        let file = "/Users/a/项目/笔记.txt"
        let current = "/Users/a/项目"

        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [folder], targetedDirectoryPath: current, isDirectory: isDirectory
        ) == folder)
        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [file], targetedDirectoryPath: current, isDirectory: isDirectory
        ) == current)
        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [], targetedDirectoryPath: current, isDirectory: isDirectory
        ) == current)
        // 多选文件夹取第一个选中的文件夹。
        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [folder, "/Users/a/另一个Folder"], targetedDirectoryPath: current, isDirectory: isDirectory
        ) == folder)
        // 没有 targetedURL 时退到第一个选中项的父目录。
        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [file], targetedDirectoryPath: "", isDirectory: isDirectory
        ) == current)
        #expect(FinderActionPlanner.destinationDirectory(
            selectedPaths: [], targetedDirectoryPath: "", isDirectory: isDirectory
        ) == nil)
    }

    @Test("重名递增：未命名 → 未命名 2 → 未命名 3；文件保留扩展名")
    func uniqueFileName() {
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名", fileExtension: "txt", existingNames: []) == "未命名.txt")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名", fileExtension: "txt", existingNames: ["未命名.txt"]) == "未命名 2.txt")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名", fileExtension: "txt", existingNames: ["未命名.txt", "未命名 2.txt"]) == "未命名 3.txt")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名文件夹", fileExtension: "", existingNames: []) == "未命名文件夹")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名文件夹", fileExtension: "", existingNames: ["未命名文件夹"]) == "未命名文件夹 2")
        // 空名字与非法扩展名有兜底。
        #expect(FinderActionPlanner.uniqueFileName(base: "  ", fileExtension: "", existingNames: []) == "Untitled")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名", fileExtension: "../md", existingNames: []) == "未命名.md")
        #expect(FinderActionPlanner.uniqueFileName(base: "未命名", fileExtension: "!!!", existingNames: []) == "未命名.txt")
    }

    @Test("复制路径：多选取换行、无选取复制当前目录、Option 换反斜杠")
    func copyPath() {
        #expect(FinderActionPlanner.copyPathText(
            selectedPaths: ["/Users/a/one.txt", "/Users/a/二.txt"],
            targetedDirectoryPath: "/Users/a",
            optionHeld: false
        ) == "/Users/a/one.txt\n/Users/a/二.txt")

        #expect(FinderActionPlanner.copyPathText(
            selectedPaths: [],
            targetedDirectoryPath: "/Users/a/项目",
            optionHeld: false
        ) == "/Users/a/项目")

        #expect(FinderActionPlanner.copyPathText(
            selectedPaths: ["/Users/a/one.txt"],
            targetedDirectoryPath: "/Users/a",
            optionHeld: true
        ) == "\\Users\\a\\one.txt")

        #expect(FinderActionPlanner.copyPathText(
            selectedPaths: [],
            targetedDirectoryPath: "",
            optionHeld: false
        ) == "")
    }

    @Test("打开方式：编辑器可用时文件/文件夹进编辑器，Xcode 项目进 Xcode")
    func openPlanWithEditor() {
        let xcodeProject = "/Users/a/项目Folder"
        let editorAvailable = true
        let plan = FinderActionPlanner.openPlan(
            selectedPaths: ["/Users/a/笔记.txt"],
            targetedDirectoryPath: "/Users/a",
            isDirectory: isDirectory,
            isXcodeProject: { _ in false },
            editorAvailable: editorAvailable
        )
        #expect(plan.editorItems == ["/Users/a/笔记.txt"])
        #expect(plan.xcodeProjects.isEmpty)
        #expect(plan.terminalFallbackDirectory == nil)

        let projectPlan = FinderActionPlanner.openPlan(
            selectedPaths: [xcodeProject],
            targetedDirectoryPath: "/Users/a",
            isDirectory: isDirectory,
            isXcodeProject: { $0 == xcodeProject },
            editorAvailable: editorAvailable
        )
        #expect(projectPlan.xcodeProjects == [xcodeProject])
        #expect(projectPlan.editorItems.isEmpty)

        // 空白处右键：把当前目录交给编辑器。
        let blankPlan = FinderActionPlanner.openPlan(
            selectedPaths: [],
            targetedDirectoryPath: "/Users/a/项目",
            isDirectory: isDirectory,
            isXcodeProject: { _ in false },
            editorAvailable: true
        )
        #expect(blankPlan.editorItems == ["/Users/a/项目"])
    }

    @Test("没有可用编辑器时回退到默认终端目录")
    func openPlanFallsBackToTerminal() {
        let file = "/Users/a/项目/笔记.txt"
        let plan = FinderActionPlanner.openPlan(
            selectedPaths: [file],
            targetedDirectoryPath: "/Users/a/项目",
            isDirectory: isDirectory,
            isXcodeProject: { _ in false },
            editorAvailable: false
        )
        #expect(plan.editorItems.isEmpty)
        #expect(plan.xcodeProjects.isEmpty)
        #expect(plan.terminalFallbackDirectory == "/Users/a/项目")

        // Xcode 项目即使没有默认编辑器，也直接交给 Xcode。
        let project = "/Users/a/项目Folder"
        let projectPlan = FinderActionPlanner.openPlan(
            selectedPaths: [project],
            targetedDirectoryPath: "/Users/a",
            isDirectory: isDirectory,
            isXcodeProject: { $0 == project },
            editorAvailable: false
        )
        #expect(projectPlan.xcodeProjects == [project])
        #expect(projectPlan.terminalFallbackDirectory == nil)

        // 全空输入返回 none。
        #expect(FinderActionPlanner.openPlan(
            selectedPaths: [],
            targetedDirectoryPath: "",
            isDirectory: isDirectory,
            isXcodeProject: { _ in false },
            editorAvailable: false
        ) == .none)
    }

    @Test("项目识别只看文件名，不读内容")
    func projectDetection() {
        #expect(FinderProjectDetector.isXcodeProject(fileNames: ["ZWGCore", "zWGestures.xcodeproj", "README.md"]))
        #expect(FinderProjectDetector.isXcodeProject(fileNames: ["App.xcworkspace"]))
        #expect(FinderProjectDetector.isXcodeProject(fileNames: ["Notes.APP.XCODEPROJ"]))
        #expect(!FinderProjectDetector.isXcodeProject(fileNames: ["README.md", "Package.swift", "src"]))
        #expect(!FinderProjectDetector.isXcodeProject(fileNames: []))
    }

    @Test("文件扩展名清洗只留字母数字")
    func sanitizesExtensions() {
        #expect(FinderActionPlanner.normalizedFileExtension("MD") == "md")
        #expect(FinderActionPlanner.normalizedFileExtension(".txt") == "txt")
        #expect(FinderActionPlanner.normalizedFileExtension("../../etc") == "etc")
        #expect(FinderActionPlanner.normalizedFileExtension(nil) == "txt")
        #expect(FinderActionPlanner.normalizedFileExtension("", fallback: "") == "")
    }

    @Test("选中全是文件时隐藏新建文件/新建文件夹，其他情况照配置显示")
    func hidesCreateItemsForFileSelection() {
        let all = FinderMenuItemID.defaultOrder

        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: [.file]) == [
            .copyPath, .openTerminalHere, .openInEditorOrTerminal,
        ])
        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: [.file, .file]) == [
            .copyPath, .openTerminalHere, .openInEditorOrTerminal,
        ])
        // 选中文件夹：保留新建项（建在该文件夹内）。
        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: [.folder]) == all)
        // 文件与文件夹混合：有文件夹可建，保留。
        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: [.file, .folder]) == all)
        // 空白处右键（无选中项）：保留。
        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: []) == all)
        // 类型未知：不擅自隐藏。
        #expect(FinderActionPlanner.visibleMenuItems(enabled: all, selection: [.unknown]) == all)
        // 用户原本就禁用的项不会被重新加回来。
        #expect(FinderActionPlanner.visibleMenuItems(
            enabled: [.newFile, .copyPath],
            selection: [.file]
        ) == [.copyPath])
    }
}
