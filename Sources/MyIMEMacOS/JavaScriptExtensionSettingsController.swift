@preconcurrency import AppKit
import SwiftUI
import MyIMECore

/// The JavaScript extensions as the settings list them, and the dialog that
/// asks before bundled extensions edited locally are updated. At launch
/// after an update of myim the list opens in a panel of its own, with no
/// input session needed
final class JavaScriptExtensionSettingsController: ObservableObject {
    /// Nil until the extensions were read
    @Published private(set) var items: [JavaScriptExtensionClient.ExtensionInfo]?
    @Published private(set) var runtimeError: String?
    @Published private(set) var updateError: String?

    private let client: JavaScriptExtensionClient
    private var panel: NSPanel?
    private var isPresentingUpdateConfirmation = false

    init(client: JavaScriptExtensionClient) {
        self.client = client
    }

    /// Whether the update dialog is open, so another is not opened
    var isPresentingUpdates: Bool { isPresentingUpdateConfirmation }

    var conflicts: [String] {
        (items ?? []).filter { $0.updateState == .updateAvailable }
            .map(\.fileName).sorted()
    }

    /// Opens the list with the update dialog for the bundled extensions in
    /// conflict, as at launch after an update of myim
    func offerUpdates() {
        let isNew = panel == nil
        let panel = panel ?? makePanel()
        self.panel = panel
        refresh { [weak panel] in panel }
        NSApp.activate(ignoringOtherApps: true)
        if isNew { panel.center() }
        panel.makeKeyAndOrderFront(nil)
        // Shown even when macOS keeps another app active, as at launch
        panel.orderFrontRegardless()
    }

    /// Reads the extensions again; with a window to show it on, the update
    /// dialog opens for those in conflict. The window is asked for once they
    /// were read, when the list may no longer be shown
    func refresh(confirmingUpdatesOn window: @escaping () -> NSWindow? = { nil }) {
        Task { [weak self] in
            guard let self else { return }
            await client.validateExtensions()
            let result = await client.extensionInfos()
            await MainActor.run {
                self.items = result.items
                self.runtimeError = result.runtimeError
                if let window = window() {
                    self.confirmUpdates(on: window)
                }
            }
        }
    }

    func use(_ fileName: String, _ isUsed: Bool) {
        JavaScriptExtensionClient.setEnabled(isUsed, fileName: fileName)
        refresh()
    }

    func reload() {
        Task { [weak self] in
            guard let self else { return }
            await client.reload()
            await MainActor.run { self.refresh() }
        }
    }

    func openDirectory() {
        guard let directory = JavaScriptExtensionClient
            .prepareUserExtensionDirectory() else {
            JavaScriptExtensionDirectoryPresenter.showError(
                title: "拡張フォルダを開けません",
                message: "Application Supportフォルダが見つかりません"
            )
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            JavaScriptExtensionDirectoryPresenter.open(directory)
        } catch {
            JavaScriptExtensionDirectoryPresenter.showError(
                title: "拡張フォルダを開けません",
                message: error.localizedDescription
            )
        }
    }

    /// Updates an extension whose older version was kept
    func updateKept(_ fileName: String) {
        Task { [weak self] in
            guard let self else { return }
            let error = await client.resolveExtensionUpdates(
                fileNames: [fileName],
                resolution: .update
            )
            await MainActor.run {
                self.updateError = error
                self.refresh()
            }
        }
    }

    func confirmUpdates(on panel: NSWindow) {
        let fileNames = conflicts
        guard !fileNames.isEmpty,
              !isPresentingUpdateConfirmation,
              panel.attachedSheet == nil else { return }
        isPresentingUpdateConfirmation = true
        let alert = NSAlert()
        alert.messageText = "標準JavaScript拡張を更新しますか"
        alert.informativeText = """
        ローカルで変更された標準拡張に、同梱の新しい版があります
        チェックしたファイルは新しい版に置き換え、現在のファイルを同じフォルダにバックアップします
        チェックを外したファイルは現在の内容を維持し、同じ版では再確認しません
        """
        let choices = NSStackView()
        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 4
        let boxes = fileNames.map { fileName in
            let box = NSButton(checkboxWithTitle: fileName, target: nil, action: nil)
            box.state = .on
            choices.addArrangedSubview(box)
            return (fileName, box)
        }
        choices.frame = NSRect(origin: .zero, size: choices.fittingSize)
        alert.accessoryView = choices
        // The dialog can open by itself while the user types elsewhere,
        // so Return does not apply it; only a click does
        alert.addButton(withTitle: "適用").keyEquivalent = ""
        alert.addButton(withTitle: "後で")
        alert.beginSheetModal(for: panel) { [weak self] response in
            guard let self else { return }
            // Not answering changes nothing; it is asked again next time
            guard response == .alertFirstButtonReturn else {
                self.isPresentingUpdateConfirmation = false
                return
            }
            let updating = Set(boxes.filter { $0.1.state == .on }.map(\.0))
            let keeping = Set(fileNames).subtracting(updating)
            Task { [weak self] in
                guard let self else { return }
                let error = await self.client.applyExtensionUpdateChoices(
                    updating: updating,
                    keeping: keeping
                )
                await MainActor.run {
                    self.isPresentingUpdateConfirmation = false
                    self.updateError = error
                    self.refresh()
                }
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "JavaScript拡張"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        // Opened on the Space in use, also over an app in full screen, as
        // when the update dialog opens by itself at launch
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let content = NSHostingView(rootView: JavaScriptExtensionSettingsView(
            controller: self,
            confirmUpdates: { [weak self, weak panel] in
                if let panel { self?.confirmUpdates(on: panel) }
            },
            releaseFocus: { [weak panel] in panel?.makeFirstResponder(nil) }
        ))
        content.sizingOptions = []
        panel.contentView = content
        panel.minSize = NSSize(width: 460, height: 300)
        return panel
    }
}

struct JavaScriptExtensionSettingsView: View {
    typealias ExtensionInfo = JavaScriptExtensionClient.ExtensionInfo

    @ObservedObject var controller: JavaScriptExtensionSettingsController
    let confirmUpdates: () -> Void
    /// Takes the focus off a button that goes away with its row
    let releaseFocus: () -> Void

    var body: some View {
        Form {
            Section {
                SettingsActionRow(
                    title: "拡張フォルダ",
                    action: "開く",
                    perform: controller.openDirectory
                )
                SettingsActionRow(
                    title: "拡張ファイルの変更",
                    action: "再読み込み",
                    perform: controller.reload
                )
                if !controller.conflicts.isEmpty {
                    SettingsActionRow(
                        title: "標準拡張の更新",
                        detail: "\(controller.conflicts.count)件",
                        action: "確認",
                        perform: confirmUpdates
                    )
                }
                ForEach(
                    [controller.runtimeError, controller.updateError]
                        .compactMap { $0 },
                    id: \.self
                ) {
                    Text($0).foregroundColor(.red)
                }
            }
            if let items = controller.items {
                // Those left out keep their files and updates, and can be
                // added back
                section("使用中", items.filter(\.isEnabled))
                section("未使用", items.filter { !$0.isEnabled })
                if items.isEmpty {
                    Text("拡張なし").foregroundColor(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [ExtensionInfo]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items, id: \.fileName) { row(for: $0) }
            }
        }
    }

    private func row(for item: ExtensionInfo) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.fileName)
                Text(item.prefix.map { "prefix: \($0)" } ?? "prefix: すべて")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(statusText(for: item))
                    .font(.caption)
                    .foregroundColor(statusColor(for: item))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if item.updateState == .updateKept {
                Button("更新") { controller.updateKept(item.fileName) }
                    .accessibilityLabel("\(item.fileName)を更新")
            }
            Button(item.isEnabled ? "除外" : "追加") {
                releaseFocus()
                controller.use(item.fileName, !item.isEnabled)
            }
            .accessibilityLabel(
                "\(item.fileName)を\(item.isEnabled ? "除外" : "追加")"
            )
        }
    }

    private func statusText(for item: ExtensionInfo) -> String {
        let updateStatus = switch item.updateState {
        case .bundledCurrent:
            "同梱拡張 · 最新"
        case .bundledModified:
            "同梱拡張 · ローカル変更あり"
        case .updateAvailable:
            "同梱拡張 · 更新あり · ローカル変更あり"
        case .updateKept:
            "同梱拡張 · 古いバージョンを維持中"
        case .userExtension:
            "ユーザー拡張"
        }
        guard item.isEnabled else { return updateStatus }
        switch item.status?.state {
        case .ready:
            return updateStatus
        case .error:
            return updateStatus + " · " + (item.status?.message ?? "エラー")
        case .disabled:
            return updateStatus + " · 無効"
        case nil:
            return updateStatus
        }
    }

    private func statusColor(for item: ExtensionInfo) -> Color {
        guard item.isEnabled else { return .secondary }
        if item.status?.state == .error { return .red }
        if item.updateState == .updateAvailable { return .orange }
        return .secondary
    }
}
