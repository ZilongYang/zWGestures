import AppKit
import Foundation

/// 执行访达右键菜单回传的动作。
///
/// 扩展在沙盒里写不了用户选中的目录（见 docs/PLAN-2026-12-26.md §1.3），所以所有文件操作、
/// 剪贴板和打开应用都在这个未沙盒的主 App 进程里做。
@MainActor
final class FinderActionRunner {
    private let fileManager = FileManager.default

    func perform(_ message: FinderActionMessage, config: FinderMenuConfig) {
        guard let id = FinderMenuItemID(rawValue: message.itemID) else {
            Log.finder.error("收到未知的访达菜单动作：\(message.itemID, privacy: .public)")
            return
        }
        let context = FinderSelectionContext(
            selectedPaths: message.selectedPaths,
            targetedDirectoryPath: message.targetedDirectoryPath,
            optionHeld: message.optionHeld
        )
        Log.finder.notice("""
            执行访达菜单动作 \(message.itemID, privacy: .public) \
            (选中 \(message.selectedPaths.count, privacy: .public) 项，\
            当前目录 \(message.targetedDirectoryPath, privacy: .public))
            """)

        switch id {
        case .newFile:
            let rawExtension = message.newFileExtension ?? config.newFileTypes.first
            createFile(context: context, fileExtension: rawExtension)
        case .newFolder:
            createFolder(context: context)
        case .copyPath:
            copyPath(context: context)
        case .openTerminalHere:
            openTerminalHere(context: context, config: config)
        case .openInEditorOrTerminal:
            openInEditorOrTerminal(context: context, config: config)
        }
    }

    // MARK: - 新建

    private func createFile(context: FinderSelectionContext, fileExtension: String?) {
        guard let directory = destination(for: context), isDirectory(directory) else {
            presentFailure(L10n.text(.finderErrorNoTargetDirectory))
            return
        }
        let fileExtension = FinderActionPlanner.normalizedFileExtension(fileExtension, fallback: "txt")
        let name = FinderActionPlanner.uniqueFileName(
            base: L10n.text(.finderUntitled),
            fileExtension: fileExtension,
            existingNames: existingNames(in: directory)
        )
        let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
        guard fileManager.createFile(atPath: url.path, contents: Data(), attributes: nil) else {
            presentFailure(L10n.format(.finderErrorCreateFileFormat, url.path))
            return
        }
        Log.finder.notice("已新建文件：\(url.path, privacy: .public)")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private func createFolder(context: FinderSelectionContext) {
        guard let directory = destination(for: context), isDirectory(directory) else {
            presentFailure(L10n.text(.finderErrorNoTargetDirectory))
            return
        }
        let name = FinderActionPlanner.uniqueFileName(
            base: L10n.text(.finderUntitledFolder),
            fileExtension: "",
            existingNames: existingNames(in: directory)
        )
        let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
        do {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false, attributes: nil)
        } catch {
            presentFailure(L10n.format(.finderErrorCreateFolderFormat, url.path))
            return
        }
        Log.finder.notice("已新建文件夹：\(url.path, privacy: .public)")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - 复制路径

    private func copyPath(context: FinderSelectionContext) {
        let text = FinderActionPlanner.copyPathText(
            selectedPaths: context.selectedPaths,
            targetedDirectoryPath: context.targetedDirectoryPath,
            optionHeld: context.optionHeld
        )
        guard !text.isEmpty else {
            presentFailure(L10n.text(.finderErrorNoTargetDirectory))
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        Log.finder.notice("已复制路径（\(text.count, privacy: .public) 字符）")
    }

    // MARK: - 打开终端 / 编辑器

    private func openTerminalHere(context: FinderSelectionContext, config: FinderMenuConfig) {
        guard let directory = destination(for: context), isDirectory(directory) else {
            presentFailure(L10n.text(.finderErrorNoTargetDirectory))
            return
        }
        openTerminal(at: directory, config: config)
    }

    private func openInEditorOrTerminal(context: FinderSelectionContext, config: FinderMenuConfig) {
        let editorRef = FinderAppCatalog.effectiveEditor(config: config)
        let editorAvailable = editorRef.flatMap { FinderAppCatalog.resolvedURL(for: $0) } != nil
        let plan = FinderActionPlanner.openPlan(
            selectedPaths: context.selectedPaths,
            targetedDirectoryPath: context.targetedDirectoryPath,
            isDirectory: isDirectory,
            isXcodeProject: isXcodeProject,
            editorAvailable: editorAvailable
        )
        guard !plan.isEmpty else {
            presentFailure(L10n.text(.finderErrorNoFilesToOpen))
            return
        }

        if !plan.xcodeProjects.isEmpty {
            let xcode = FinderAppRef(
                name: "Xcode",
                path: "/Applications/Xcode.app",
                bundleId: "com.apple.dt.Xcode"
            )
            guard let xcodeURL = FinderAppCatalog.resolvedURL(for: xcode) else {
                presentFailure(L10n.text(.finderErrorNoXcode))
                return
            }
            if let problem = launchOpen(application: xcodeURL, items: plan.xcodeProjects.map { URL(fileURLWithPath: $0) }) {
                presentFailure(problem)
            }
        }

        if !plan.editorItems.isEmpty {
            guard let editorRef, let editorURL = FinderAppCatalog.resolvedURL(for: editorRef) else {
                presentFailure(L10n.text(.finderErrorNoFilesToOpen))
                return
            }
            if let problem = launchOpen(application: editorURL, items: plan.editorItems.map { URL(fileURLWithPath: $0) }) {
                presentFailure(problem)
            }
        }

        if let directory = plan.terminalFallbackDirectory {
            openTerminal(at: directory, config: config)
        }
    }

    private func openTerminal(at directory: String, config: FinderMenuConfig) {
        guard let terminal = FinderAppCatalog.effectiveTerminal(config: config),
              let appURL = FinderAppCatalog.resolvedURL(for: terminal)
        else {
            presentFailure(L10n.text(.finderErrorNoTerminal))
            return
        }

        // Warp 用自己实现的 URL scheme 在新标签页里打开目录（与闪电右键一致）。
        if terminal.bundleId == "dev.warp.Warp-Stable" || appURL.lastPathComponent == "Warp.app" {
            var components = URLComponents()
            components.scheme = "warp"
            components.host = "action"
            components.path = "/new_tab"
            components.queryItems = [URLQueryItem(name: "path", value: directory)]
            if let url = components.url {
                NSWorkspace.shared.open(url)
                Log.finder.notice("已请求 Warp 打开目录：\(directory, privacy: .public)")
                return
            }
        }

        if let problem = launchOpen(
            application: appURL,
            items: [URL(fileURLWithPath: directory, isDirectory: true)]
        ) {
            presentFailure(problem)
        } else {
            Log.finder.notice("已请求 \(terminal.name, privacy: .public) 打开目录：\(directory, privacy: .public)")
        }
    }

    // MARK: - 工具

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private func isXcodeProject(_ path: String) -> Bool {
        guard isDirectory(path),
              let names = try? fileManager.contentsOfDirectory(atPath: path)
        else { return false }
        return FinderProjectDetector.isXcodeProject(fileNames: names)
    }

    private func destination(for context: FinderSelectionContext) -> String? {
        FinderActionPlanner.destinationDirectory(
            selectedPaths: context.selectedPaths,
            targetedDirectoryPath: context.targetedDirectoryPath,
            isDirectory: isDirectory
        )
    }

    private func existingNames(in directory: String) -> Set<String> {
        Set((try? fileManager.contentsOfDirectory(atPath: directory)) ?? [])
    }

    /// 用 `/usr/bin/open -a` 打开应用；成功返回 `nil`，失败返回可展示给用户的说明。
    private func launchOpen(application: URL, items: [URL]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", application.path] + items.map(\.path)
        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let detail = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = L10n.format(.finderErrorOpenFormat, application.lastPathComponent)
                return detail.isEmpty ? title : "\(title)：\(detail)"
            }
            Log.finder.notice("已打开 \(application.lastPathComponent, privacy: .public)（\(items.count, privacy: .public) 项）")
            return nil
        } catch {
            return "\(L10n.format(.finderErrorOpenFormat, application.lastPathComponent))：\(error.localizedDescription)"
        }
    }

    private func presentFailure(_ message: String) {
        Log.finder.error("访达菜单动作失败：\(message, privacy: .public)")
        let alert = NSAlert()
        alert.messageText = L10n.text(.finderErrorTitle)
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.text(.menuOK))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
