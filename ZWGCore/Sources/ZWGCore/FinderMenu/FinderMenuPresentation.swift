import Foundation

/// 主 App 界面里这 5 项的图标 / 标题 / 说明。扩展侧不编这个文件，它只维护自己的两张小表。
extension FinderMenuItemID {
    public var systemImageName: String {
        switch self {
        case .newFile: "doc.badge.plus"
        case .newFolder: "folder.badge.plus"
        case .copyPath: "doc.on.doc"
        case .openTerminalHere: "apple.terminal"
        case .openInEditorOrTerminal: "arrow.up.forward.app"
        }
    }

    public var localizedTitle: String {
        L10n.text(titleKey)
    }

    public var localizedDetail: String {
        L10n.text(detailKey)
    }

    private var titleKey: L10n.Key {
        switch self {
        case .newFile: .finderMenuItemNewFile
        case .newFolder: .finderMenuItemNewFolder
        case .copyPath: .finderMenuItemCopyPath
        case .openTerminalHere: .finderMenuItemOpenTerminalHere
        case .openInEditorOrTerminal: .finderMenuItemOpenInEditorOrTerminal
        }
    }

    private var detailKey: L10n.Key {
        switch self {
        case .newFile: .finderMenuItemNewFileDetail
        case .newFolder: .finderMenuItemNewFolderDetail
        case .copyPath: .finderMenuItemCopyPathDetail
        case .openTerminalHere: .finderMenuItemOpenTerminalHereDetail
        case .openInEditorOrTerminal: .finderMenuItemOpenInEditorOrTerminalDetail
        }
    }

    /// 「新建文件」子菜单里显示的类型名。
    public static func newFileTypeTitle(_ fileExtension: String) -> String {
        switch fileExtension.lowercased() {
        case "txt": L10n.text(.finderNewFileTxt)
        case "md": L10n.text(.finderNewFileMarkdown)
        case "csv": L10n.text(.finderNewFileCSV)
        default: L10n.format(.finderNewFileGenericFormat, fileExtension.uppercased())
        }
    }
}
