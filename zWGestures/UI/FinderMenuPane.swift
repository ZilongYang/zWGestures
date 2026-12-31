import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 「访达菜单」设置页：扩展状态 + 菜单布局 + 工具设置。
///
/// 只渲染 `FinderMenuSettingsModel` 与 `FinderExtensionController`，所有规则在模型里，
/// 扩展的 `pluginkit` 操作在控制器里。
struct FinderMenuPane: View {
    @ObservedObject var model: FinderMenuSettingsModel
    @ObservedObject var extensionController: FinderExtensionController

    @State private var editorCandidates: [FinderAppRef] = []
    @State private var terminalCandidates: [FinderAppRef] = []
    @State private var draggingRowID: FinderMenuItemID?
    @State private var dropTargetRowID: FinderMenuItemID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                extensionSection
                Divider()
                layoutSection
                Divider()
                toolsSection
            }
            .padding(18)
        }
        .onAppear {
            refreshCandidates()
            extensionController.refresh()
        }
    }

    // MARK: - 扩展状态

    private var extensionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(L10n.text(.finderMenuExtensionSection), detail: nil)
            HStack(spacing: 8) {
                Circle()
                    .fill(extensionStatusColor)
                    .frame(width: 8, height: 8)
                Text(extensionStatusText)
                    .font(.callout)
                Spacer()
                Button(L10n.text(.finderMenuRefresh)) {
                    extensionController.refresh()
                }
                if extensionController.status != .enabled {
                    Button(L10n.text(.finderMenuExtensionEnable)) {
                        enableExtension()
                    }
                    Button(L10n.text(.finderMenuExtensionOpenSettings)) {
                        extensionController.openSystemSettings()
                    }
                }
            }
            Text(L10n.text(.finderMenuExtensionHelp))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var extensionStatusText: String {
        switch extensionController.status {
        case .enabled: L10n.text(.finderMenuExtensionEnabled)
        case .disabled: L10n.text(.finderMenuExtensionDisabled)
        case .notRegistered: L10n.text(.finderMenuExtensionNotFound)
        case .unknown: L10n.text(.finderMenuExtensionUnknown)
        }
    }

    private var extensionStatusColor: Color {
        switch extensionController.status {
        case .enabled: .green
        case .disabled: .orange
        case .notRegistered: .red
        case .unknown: .secondary
        }
    }

    private func enableExtension() {
        guard !extensionController.enable() else { return }
        let alert = NSAlert()
        alert.messageText = L10n.text(.finderMenuExtensionEnableFailed)
        alert.alertStyle = .warning
        alert.informativeText = L10n.text(.finderMenuExtensionEnableFailedDetail)
        alert.addButton(withTitle: L10n.text(.menuOK))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - 菜单布局

    private var layoutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                heading(L10n.text(.finderMenuLayoutSection), detail: L10n.text(.finderMenuLayoutDetail))
                Spacer()
                HStack(spacing: 6) {
                    Button(L10n.text(.finderMenuEnableAll)) { model.enableAll() }
                        .disabled(model.rows.allSatisfy { $0.enabled })
                    Button(L10n.text(.finderMenuDisableAll)) { model.disableAll() }
                        .disabled(model.rows.allSatisfy { !$0.enabled })
                    Button(L10n.text(.finderMenuResetOrder)) { model.resetOrder() }
                }
                .controlSize(.small)
            }

            VStack(spacing: 0) {
                ForEach(model.rows) { row in
                    layoutRow(row)
                    Divider()
                        .padding(.leading, 12)
                }
            }
            .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8))

            Text(L10n.text(.finderMenuOrderNote))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func layoutRow(_ row: FinderMenuSettingsModel.Row) -> some View {
        let isDropTarget = dropTargetRowID == row.id
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .help(L10n.text(.finderMenuOrderNote))

            Image(systemName: row.id.systemImageName)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.id.localizedTitle)
                    .font(.body)
                Text(row.id.localizedDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Toggle("", isOn: Binding(
                get: { row.enabled },
                set: { model.setEnabled($0, for: row.id) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .help(row.enabled ? L10n.text(.settingsEnabledHelp) : L10n.text(.settingsDisabledHelp))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(height: 2)
            }
        }
        .onDrag {
            draggingRowID = row.id
            return NSItemProvider(object: row.id.rawValue as NSString)
        }
        .onDrop(
            of: [.text],
            delegate: FinderMenuRowDropDelegate(
                onHover: { isInside in
                    dropTargetRowID = isInside ? row.id : nil
                },
                onDrop: {
                    let source = draggingRowID
                    dropTargetRowID = nil
                    draggingRowID = nil
                    guard let source, source != row.id,
                          let targetIndex = model.rows.firstIndex(where: { $0.id == row.id })
                    else { return }
                    model.move(source, toKnownIndex: targetIndex)
                }
            )
        )
    }

    // MARK: - 工具设置

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(L10n.text(.finderMenuToolsSection), detail: L10n.text(.finderMenuToolsDetail))

            toolRow(
                title: L10n.text(.finderMenuDefaultEditor),
                help: L10n.text(.finderMenuEditorHelp),
                autoLabel: editorAutoLabel,
                selection: editorSelection,
                candidates: editorOptions,
                onChooseOther: { chooseApplication(forEditor: true) }
            )
            if editorCandidates.isEmpty {
                Text(L10n.text(.finderMenuNoEditorsDetected))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            toolRow(
                title: L10n.text(.finderMenuDefaultTerminal),
                help: L10n.text(.finderMenuTerminalHelp),
                autoLabel: terminalAutoLabel,
                selection: terminalSelection,
                candidates: terminalOptions,
                onChooseOther: { chooseApplication(forEditor: false) }
            )
        }
    }

    @ViewBuilder
    private func toolRow(
        title: String,
        help: String,
        autoLabel: String,
        selection: Binding<String>,
        candidates: [FinderAppRef],
        onChooseOther: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(title)
                    .frame(width: 110, alignment: .leading)
                Picker("", selection: selection) {
                    Text(autoLabel).tag("")
                    ForEach(candidates, id: \.path) { ref in
                        Text(ref.name).tag(ref.path)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 300, alignment: .leading)
                Button(L10n.text(.finderMenuChooseApplication)) {
                    onChooseOther()
                }
                .controlSize(.small)
                Spacer()
            }
            Text(help)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var editorSelection: Binding<String> {
        Binding(
            get: { model.editor?.path ?? "" },
            set: { path in
                if path.isEmpty {
                    model.setEditor(nil)
                } else if let ref = editorOptions.first(where: { $0.path == path }) {
                    model.setEditor(ref)
                }
            }
        )
    }

    private var terminalSelection: Binding<String> {
        Binding(
            get: { model.terminal?.path ?? "" },
            set: { path in
                if path.isEmpty {
                    model.setTerminal(nil)
                } else if let ref = terminalOptions.first(where: { $0.path == path }) {
                    model.setTerminal(ref)
                }
            }
        )
    }

    private var editorOptions: [FinderAppRef] {
        var options = editorCandidates
        if let current = model.editor, !options.contains(where: { $0.path == current.path }) {
            options.append(current)
        }
        return options
    }

    private var terminalOptions: [FinderAppRef] {
        var options = terminalCandidates
        if let current = model.terminal, !options.contains(where: { $0.path == current.path }) {
            options.append(current)
        }
        return options
    }

    private var editorAutoLabel: String {
        if let detected = editorCandidates.first {
            return L10n.format(.finderMenuAutoDetectedFormat, detected.name)
        }
        return L10n.text(.finderMenuAutoDetectNone)
    }

    private var terminalAutoLabel: String {
        if let detected = terminalCandidates.first {
            return L10n.format(.finderMenuAutoDetectedFormat, detected.name)
        }
        return L10n.text(.finderMenuAutoDetectNone)
    }

    private func refreshCandidates() {
        editorCandidates = FinderAppCatalog.installedEditors()
        terminalCandidates = FinderAppCatalog.installedTerminals()
    }

    private func chooseApplication(forEditor: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text(.dialogChoose)
        panel.message = forEditor
            ? L10n.text(.finderMenuChooseEditorTitle)
            : L10n.text(.finderMenuChooseTerminalTitle)
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ref = FinderAppCatalog.appRef(forApplicationAt: url)
        if forEditor {
            model.setEditor(ref)
            if !editorCandidates.contains(where: { $0.path == ref.path }) {
                editorCandidates.append(ref)
            }
        } else {
            model.setTerminal(ref)
            if !terminalCandidates.contains(where: { $0.path == ref.path }) {
                terminalCandidates.append(ref)
            }
        }
    }

    // MARK: - Helpers

    private func heading(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 拖拽重排：拖到某一行上即插入到该行位置。
private struct FinderMenuRowDropDelegate: DropDelegate {
    let onHover: (Bool) -> Void
    let onDrop: () -> Void

    func dropEntered(info: DropInfo) {
        onHover(true)
    }

    func dropExited(info: DropInfo) {
        onHover(false)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onHover(false)
        onDrop()
        return true
    }
}
