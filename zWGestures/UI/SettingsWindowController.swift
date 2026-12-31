import AppKit
import UniformTypeIdentifiers
import SwiftUI

/// Owns the settings window.
///
/// Everything that needs a modal (`NSAlert`) lives here rather than in `SettingsPanel`: the panel
/// stays a synchronous renderer of `SettingsModel`, which keeps it reviewable and keeps the
/// editing rules in the testable model.
@MainActor
final class SettingsWindowController {
    private let coordinator: SettingsCoordinator
    private var window: NSWindow?
    /// The gesture editor currently presented as a sheet.
    private var commandSheet: NSWindow?
    /// The editor's model, so the full-screen recorder can feed a shape back into it.
    private var gestureEditor: GestureEditorModel?
    /// The full-screen shape recorder, alive only while recording.
    private var shapeRecorder: StrokeRecordingOverlay?
    /// 访达扩展的启停与状态（设置页「访达菜单」用）。
    private let finderExtension = FinderExtensionController()

    init(coordinator: SettingsCoordinator) {
        self.coordinator = coordinator
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        // Configuration can change behind our back (a menu-bar re-import), so re-read it whenever
        // the window comes up instead of holding a stale copy.
        coordinator.reloadFromConfig()

        let window = window ?? makeWindow()
        self.window = window
        applyLanguageChange()
        finderExtension.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// 语言变了以后要补的一件事：**窗口标题**。
    ///
    /// 标题是 `NSWindow` 上的字符串，SwiftUI 管不到它，只能在这里重设。
    /// 顶部那个分段选择器同样不会自己刷新（它是 AppKit 的 `NSSegmentedControl`，段落标签只改文字、
    /// 不改 tag，SwiftUI 就不会重建控件）—— 那个由 `SettingsPanel` 里的 `.id(L10n.language)` 解决：
    /// 只重建那一个控件，而不是整块面板。整块重建会把作者当前所在的标签页重置回「手势集」。
    ///
    /// 2026-10-06 作者验收时正是这一幕：面板正文变英文了，两个分段标签和窗口标题还是中文。
    func applyLanguageChange() {
        window?.title = L10n.text(.settingsWindowTitle)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1060, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text(.settingsWindowTitle)
        window.isReleasedWhenClosed = false
        // 英文文案比中文长，窗口被拖得太窄会把分段标签和列表挤断行。
        window.contentMinSize = NSSize(width: 900, height: 600)
        window.contentView = NSHostingView(rootView: makePanel())
        window.center()
        return window
    }

    private func makePanel() -> SettingsPanel {
        SettingsPanel(
            model: coordinator.model,
            preferences: coordinator.preferences,
            finderMenu: coordinator.finderMenu,
            finderExtension: finderExtension,
            onEdit: { [weak self] index, name in
                self?.coordinator.promptRename(intentAt: index, currentName: name)
            },
            onDelete: { [weak self] index, name in
                self?.confirmDelete(intentAt: index, name: name)
            },
            onSave: { [weak self] in
                // A successful save re-applies the configuration to the running engine, so the
                // change takes effect without a restart. The panel flashes「已保存」on `true`.
                self?.coordinator.save() ?? false
            },
            onRevert: {},
            onEditGesture: { [weak self] index, name in
                self?.presentGestureEditor(forExistingGestureAt: index, name: name)
            },
            onNewGesture: { [weak self] in
                self?.presentGestureEditorForNewGesture()
            },
            onMoveGesture: { [weak self] index, offset in
                self?.coordinator.model.moveIntent(at: index, by: offset)
            },
            onMoveGestureTo: { [weak self] from, to in
                self?.coordinator.model.moveIntent(from: from, to: to)
            },
            onSetEnabled: { [weak self] index, enabled in
                self?.coordinator.model.setEnabled(at: index, to: enabled)
            },
            onAddAppTarget: { [weak self] chooseFile in
                self?.presentAddAppTarget(chooseFile: chooseFile)
            },
            onRemoveTarget: { [weak self] selection in
                self?.confirmRemoveTarget(selection)
            },
            onDuplicateGesture: { [weak self] index in
                guard let newIndex = self?.coordinator.model.duplicateIntent(at: index) else { return }
                Log.ui.debug("已复制手势到第 \(newIndex, privacy: .public) 条")
            },
            onDirtyChange: { [weak self] isDirty in
                // The standard macOS cue: a dot in the close button while edits are pending.
                self?.window?.isDocumentEdited = isDirty
            }
        )
    }

    // MARK: - Gesture editor

    /// Presents the gesture editor as an AppKit sheet.
    ///
    /// `beginSheet` rather than SwiftUI's `.sheet`: everything modal that is known to work in this
    /// app goes through AppKit, and a sheet that silently fails to appear is indistinguishable from
    /// a click that did nothing.
    ///
    /// The gesture engine is paused for the whole session, because the editor records the shape by
    /// dragging the **right** mouse button — the very button the global event tap is watching. With
    /// the tap torn down the drawing goes to our canvas instead of being turned into a gesture (and
    /// possibly executing some other command).
    private func presentGestureEditor(forExistingGestureAt index: Int, name: String) {
        guard let model = coordinator.model.intent(at: index) else {
            Log.ui.error("打开手势编辑器失败：取不到第 \(index, privacy: .public) 条手势")
            return
        }
        presentGestureEditor(
            GestureEditorModel(
                mode: .existing(index: index),
                intent: model,
                siblings: coordinator.model.selectedTargetIntents
            ),
            existingIndex: index
        )
    }

    private func presentGestureEditorForNewGesture() {
        presentGestureEditor(
            GestureEditorModel(
                newGestureNamed: defaultNewGestureName(),
                siblings: coordinator.model.selectedTargetIntents
            ),
            existingIndex: nil
        )
    }

    /// 「新手势」/「新手势 2」/… so a list of new gestures stays readable.
    private func defaultNewGestureName() -> String {
        let existing = Set(coordinator.model.selectedTarget?.intents.map(\.name) ?? [])
        guard existing.contains(L10n.text(.gestureNewName)) else { return L10n.text(.gestureNewName) }
        for number in 2...999 where !existing.contains(L10n.format(.dialogNewGestureNumberFormat, number)) {
            return L10n.format(.dialogNewGestureNumberFormat, number)
        }
        return L10n.text(.gestureNewName)
    }

    private func presentGestureEditor(_ editor: GestureEditorModel, existingIndex: Int?) {
        guard let window else {
            Log.ui.error("打开手势编辑器失败：设置窗口不存在")
            return
        }
        // Never silently refuse because a sheet reference is still around: an editor that never
        // actually appeared would otherwise block every later attempt.
        if let existing = commandSheet {
            window.endSheet(existing)
            commandSheet = nil
        }

        gestureEditor = editor
        let sheet = GestureEditorSheet(
            model: editor,
            onRecordOnScreen: { [weak self] in self?.recordShapeOnScreen() },
            onCancel: { [weak self] in self?.dismissGestureEditor() },
            onCommit: { [weak self] intent in
                guard let self else { return }
                let applied = self.coordinator.model.apply(intent: intent, at: existingIndex)
                let shape = intent.strokeStep?.directionDescription ?? L10n.text(.sheetNone)
                let outcome = existingIndex == nil ? L10n.text(.sheetAdded) : L10n.text(.sheetModified)
                Log.ui.debug("""
                    手势编辑器已提交：\(outcome, privacy: .public)，形状「\(shape, privacy: .public)」，\
                    动作 \(intent.command.typeName, privacy: .public)，成功 \(applied, privacy: .public)
                    """)
                self.dismissGestureEditor()
            }
        )

        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 740),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheetWindow.title = existingIndex == nil ? L10n.text(.gestureNewName) : L10n.text(.gestureSheetEditTitle)
        sheetWindow.contentMinSize = NSSize(width: 700, height: 640)
        sheetWindow.contentView = NSHostingView(rootView: sheet)
        commandSheet = sheetWindow
        coordinator.beginShapeEditing()
        window.beginSheet(sheetWindow)
    }

    private func dismissGestureEditor() {
        shapeRecorder?.end()
        shapeRecorder = nil
        gestureEditor = nil
        guard let window, let sheet = commandSheet else {
            coordinator.endShapeEditing()
            return
        }
        window.endSheet(sheet)
        commandSheet = nil
        coordinator.endShapeEditing()
    }

    /// Starts recording a shape on the whole screen.
    ///
    /// Recording is rejected while it would be confusing rather than silently doing something: the
    /// model refuses a stroke that is too short, and the overlay then says why and stays open.
    private func recordShapeOnScreen() {
        guard let editor = gestureEditor else { return }
        let recorder = shapeRecorder ?? StrokeRecordingOverlay()
        shapeRecorder = recorder
        recorder.begin(
            onDraw: { points in editor.recordStroke(screenPoints: points) },
            onCancel: { [weak self] in
                self?.shapeRecorder = nil
            }
        )
    }

    // MARK: - Application targets

    /// Opens the「添加应用手势集」sheet, or the file picker directly.
    private func presentAddAppTarget(chooseFile: Bool) {
        if chooseFile {
            chooseApplicationFile()
            return
        }
        guard let window, commandSheet == nil else { return }

        let sheet = AddAppTargetSheet(
            runningApps: runningAppCandidates(),
            onChooseFile: { [weak self] in
                self?.chooseApplicationFile()
            },
            onCancel: { [weak self] in self?.dismissGestureEditor() },
            onAdd: { [weak self] candidate in
                self?.addApplicationTarget(candidate)
            }
        )

        let sheetWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 460),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheetWindow.title = L10n.text(.addAppSheetTitle)
        sheetWindow.contentView = NSHostingView(rootView: sheet)
        commandSheet = sheetWindow
        window.beginSheet(sheetWindow)
    }

    /// Running applications that could be given a gesture set.
    ///
    /// Only regular apps (ones with a real window and Dock presence) and only those with an identity
    /// the resolver could match — otherwise the list would be full of background agents that can
    /// never receive a gesture.
    private func runningAppCandidates() -> [WGAppCandidate] {
        let ownBundleIdentifier = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var candidates: [WGAppCandidate] = []

        for application in NSWorkspace.shared.runningApplications {
            guard application.activationPolicy == .regular else { continue }
            let identifier = application.bundleIdentifier
            guard identifier != ownBundleIdentifier else { continue }
            let path = application.bundleURL?.path
            guard identifier != nil || path != nil else { continue }
            let key = identifier ?? path ?? ""
            guard seen.insert(key).inserted else { continue }
            candidates.append(WGAppCandidate(
                name: application.localizedName ?? application.bundleURL?.lastPathComponent ?? key,
                bundleId: identifier,
                path: path
            ))
        }
        return candidates.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func chooseApplicationFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.text(.dialogChoose)
        panel.message = L10n.text(.dialogChooseAppTitle)
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let bundle = Bundle(url: url)
        let name = (bundle?.localizedInfoDictionary?["CFBundleName"] as? String)
            ?? (bundle?.infoDictionary?["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        addApplicationTarget(WGAppCandidate(
            name: name,
            bundleId: bundle?.bundleIdentifier,
            path: url.path
        ))
    }

    /// Adds the target and selects it, or explains why it could not be added.
    private func addApplicationTarget(_ candidate: WGAppCandidate) {
        switch coordinator.model.addApplicationTarget(candidate) {
        case .success(let selection):
            coordinator.model.selection = selection
            Log.ui.debug("""
                已添加应用手势集：\(candidate.name, privacy: .public) \
                (\(candidate.bundleId ?? candidate.path ?? "?", privacy: .public))
                """)
            dismissGestureEditor()
        case .failure(let problem):
            let alert = NSAlert()
            alert.messageText = L10n.text(.dialogCannotAddApp)
            alert.alertStyle = .warning
            alert.informativeText = problem.errorDescription ?? L10n.text(.dialogUnknownReason)
            alert.addButton(withTitle: L10n.text(.menuOK))
            alert.runModal()
        }
    }

    private func confirmRemoveTarget(_ selection: SettingsModel.Selection) {
        guard coordinator.model.canRemoveTarget(selection),
              let target = coordinator.model.targets.first(where: { candidate in
                  switch selection {
                  case .general: candidate.kind == .general
                  case .app(let id): candidate.id == id
                  case .special(let id): candidate.id == id
                  case .group(let id): candidate.id == id
                  }
              })
        else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.format(.dialogRemoveTargetFormat, target.displayName)
        alert.alertStyle = .warning
        alert.informativeText = """
            这个手势集里的 \(target.intents.count) 条手势会一起移除。
            全局手势集不能移除（它是一切的后备）。

            移除只作用于编辑中的配置，点「保存」后才会写入 config.json；            写入前的旧版本会自动备份到 Backups 目录。
            """
        alert.addButton(withTitle: L10n.text(.dialogRemove))
        alert.addButton(withTitle: L10n.text(.dialogCancel))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        coordinator.model.removeTarget(selection)
    }

    private func confirmDelete(intentAt index: Int, name: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L10n.format(.dialogDeleteGestureFormat, name)
        alert.alertStyle = .warning
        alert.informativeText = L10n.text(.dialogDeleteGestureMessage)
        alert.addButton(withTitle: L10n.text(.dialogDelete))
        alert.addButton(withTitle: L10n.text(.dialogCancel))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Deliberately no engine.apply here: the running engine keeps the saved configuration
        // until the edit is saved, so what runs always matches what is on disk.
        coordinator.model.deleteIntent(at: index)
    }
}
