import Foundation

/// 一次访达右键动作的上下文。
public struct FinderSelectionContext: Equatable, Sendable {
    public var selectedPaths: [String]
    public var targetedDirectoryPath: String
    public var optionHeld: Bool

    public init(
        selectedPaths: [String],
        targetedDirectoryPath: String,
        optionHeld: Bool = false
    ) {
        self.selectedPaths = selectedPaths
        self.targetedDirectoryPath = targetedDirectoryPath
        self.optionHeld = optionHeld
    }
}

/// 「在编辑器 / 终端中打开」的规划结果。逻辑在 ZWGCore 里可单测，App 只负责照着执行。
public struct FinderOpenPlan: Equatable, Sendable {
    /// 用默认编辑器打开的文件或非 Xcode 项目文件夹。
    public var editorItems: [String]
    /// 用 Xcode 打开的项目文件夹。
    public var xcodeProjects: [String]
    /// 没有可用编辑器时，回退到默认终端打开的目录。
    public var terminalFallbackDirectory: String?

    public static let none = FinderOpenPlan(
        editorItems: [],
        xcodeProjects: [],
        terminalFallbackDirectory: nil
    )

    public var isEmpty: Bool {
        editorItems.isEmpty && xcodeProjects.isEmpty && terminalFallbackDirectory == nil
    }
}

/// 访达右键 5 项功能的纯逻辑：目标目录、重名递增、路径格式、打开方式。
public enum FinderActionPlanner {
    // MARK: - 目标目录

    /// 新建文件 / 新建文件夹 / 在此处打开终端 / 编辑器回退共用的目标目录判定：
    /// - 选中了文件夹（一个或多个）→ 第一个选中的文件夹内；
    /// - 只选中文件 → 文件所在目录（Finder 给的 `targetedURL`）；
    /// - 空白处右键 → 当前窗口目录；
    /// - `targetedURL` 缺失时退到第一个选中项的父目录。
    public static func destinationDirectory(
        selectedPaths: [String],
        targetedDirectoryPath: String,
        isDirectory: (String) -> Bool
    ) -> String? {
        if let folder = selectedPaths.first(where: isDirectory) {
            return folder
        }
        if !targetedDirectoryPath.isEmpty {
            return targetedDirectoryPath
        }
        if let first = selectedPaths.first {
            return parentPath(of: first)
        }
        return nil
    }

    public static func parentPath(of path: String) -> String {
        let url = URL(fileURLWithPath: path)
        return url.deletingLastPathComponent().path
    }

    // MARK: - 重名递增

    /// `base.ext` → 冲突时 `base 2.ext`、`base 3.ext`…；`fileExtension` 为空表示文件夹。
    public static func uniqueFileName(
        base: String,
        fileExtension: String,
        existingNames: Set<String>
    ) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let nameBase = trimmedBase.isEmpty ? "Untitled" : trimmedBase
        let rawExtension = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let ext = rawExtension.isEmpty
            ? ""
            : normalizedFileExtension(fileExtension, fallback: "txt")

        func candidate(_ number: Int) -> String {
            let numbered = number <= 1 ? nameBase : "\(nameBase) \(number)"
            return ext.isEmpty ? numbered : "\(numbered).\(ext)"
        }

        var number = 1
        var name = candidate(number)
        while existingNames.contains(name) {
            number += 1
            name = candidate(number)
        }
        return name
    }

    // MARK: - 复制路径

    /// 有选中项复制选中项（多行），否则复制当前窗口目录；按住 Option 换成 Windows 风格。
    public static func copyPathText(
        selectedPaths: [String],
        targetedDirectoryPath: String,
        optionHeld: Bool
    ) -> String {
        let paths: [String]
        if selectedPaths.isEmpty {
            paths = targetedDirectoryPath.isEmpty ? [] : [targetedDirectoryPath]
        } else {
            paths = selectedPaths
        }
        return paths
            .filter { !$0.isEmpty }
            .map { optionHeld ? windowsPath($0) : $0 }
            .joined(separator: "\n")
    }

    /// 闪电右键的「Windows 格式」在 macOS 上就是把分隔符换成反斜杠（没有盘符可换）。
    public static func windowsPath(_ path: String) -> String {
        path.replacingOccurrences(of: "/", with: "\\")
    }

    // MARK: - 在编辑器 / 终端中打开

    /// - 选中的 Xcode 项目文件夹 → Xcode；
    /// - 其他文件或文件夹 → 默认编辑器；
    /// - 没有可用编辑器 → 回退到默认终端，打开目标目录（与「在此处打开终端」一致）。
    public static func openPlan(
        selectedPaths: [String],
        targetedDirectoryPath: String,
        isDirectory: (String) -> Bool,
        isXcodeProject: (String) -> Bool,
        editorAvailable: Bool
    ) -> FinderOpenPlan {
        let items = (selectedPaths.isEmpty ? [targetedDirectoryPath] : selectedPaths)
            .filter { !$0.isEmpty }
        guard !items.isEmpty else { return .none }

        var plan = FinderOpenPlan.none
        for item in items {
            if isDirectory(item) && isXcodeProject(item) {
                plan.xcodeProjects.append(item)
            } else if editorAvailable {
                plan.editorItems.append(item)
            } else if plan.terminalFallbackDirectory == nil {
                plan.terminalFallbackDirectory = destinationDirectory(
                    selectedPaths: selectedPaths,
                    targetedDirectoryPath: targetedDirectoryPath,
                    isDirectory: isDirectory
                ) ?? (isDirectory(item) ? item : parentPath(of: item))
            }
        }
        return plan
    }

    // MARK: - 新建文件类型

    public static func normalizedFileExtension(
        _ raw: String?,
        fallback: String = "txt"
    ) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let safe = String(trimmed.filter { $0.isLetter || $0.isNumber })
        return safe.isEmpty ? fallback : safe.lowercased()
    }
}

/// 项目识别的纯逻辑：只看文件名，不读取任何文件内容（与闪电右键的「本地识别、不读内容」一致）。
public enum FinderProjectDetector {
    public static func isXcodeProject(fileNames: [String]) -> Bool {
        fileNames.contains { name in
            let lower = name.lowercased()
            return lower.hasSuffix(".xcodeproj") || lower.hasSuffix(".xcworkspace")
        }
    }
}

/// 列表里一个选中项的类型（扩展用它决定菜单项是否显示）。
public enum FinderSelectionKind: Equatable, Sendable {
    case file
    case folder
    /// 取不到元数据（例如受保护目录）时不擅自隐藏菜单项。
    case unknown
}

extension FinderActionPlanner {
    /// 根据选中项类型过滤菜单项：
    /// - 选中的全是文件 → 不显示「新建文件」「新建文件夹」（没有可以创建到的地方）；
    /// - 选中文件夹、文件与文件夹混合、空白处右键（无选中项）或类型未知 → 全部按配置显示。
    public static func visibleMenuItems(
        enabled: [FinderMenuItemID],
        selection: [FinderSelectionKind]
    ) -> [FinderMenuItemID] {
        let selectedOnlyFiles = !selection.isEmpty && selection.allSatisfy { $0 == .file }
        guard selectedOnlyFiles else { return enabled }
        return enabled.filter { $0 != .newFile && $0 != .newFolder }
    }
}
