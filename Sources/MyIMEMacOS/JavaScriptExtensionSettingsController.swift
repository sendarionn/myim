@preconcurrency import AppKit
import SwiftUI
import MyIMECore

/// The user's own extensions as the settings list them, and the dialog that
/// asks before standard scripts edited locally are replaced by the bundled
/// ones. At launch after an update of myim the list opens in a panel of its
/// own, with no input session needed
final class JavaScriptExtensionSettingsController: ObservableObject {
    /// Nil until the extensions were read
    @Published private(set) var items: [JavaScriptExtensionClient.ExtensionInfo]?
    /// Standard features edited or left out of use as extensions before
    @Published private(set) var inherited:
        [JavaScriptExtensionClient.InheritedStandardExtension] = []
    @Published private(set) var conflicts: [String] = []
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

    /// Opens the list with the update dialog for the edited standard scripts
    /// in conflict, as at launch after an update of myim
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
                self.show(result)
                if let window = window() {
                    self.confirmUpdates(on: window)
                }
            }
        }
    }

    /// Reads the files again without running them, for the settings of the
    /// standard features
    func refreshInherited() {
        Task { [weak self] in
            guard let self else { return }
            let result = await client.extensionInfos()
            await MainActor.run { self.show(result) }
        }
    }

    private func show(_ infos: JavaScriptExtensionClient.ExtensionInfos) {
        items = infos.items
        inherited = infos.inherited
        conflicts = infos.conflicts
        runtimeError = infos.runtimeError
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

    /// Uses the bundled script again in place of an edited one
    func useBundled(_ fileName: String) {
        Task { [weak self] in
            guard let self else { return }
            let error = await client.useBundledExtension(fileName)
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
        alert.messageText = "編集済みの標準機能の切り替え"
        alert.informativeText = """
        次のファイルの編集内容は、設定へ引き継げない。
        チェックしたファイルは同じフォルダにバックアップし、標準機能に切り替える。
        チェックを外したファイルは編集版を使い続け、次の更新まで確認しない。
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
        panel.title = "拡張機能"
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
                        title: "編集済みの標準機能",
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
                // Those left out keep their files, and can be added back
                section("使用中", items.filter(\.isEnabled))
                section("未使用", items.filter { !$0.isEnabled })
                if items.isEmpty {
                    Text("拡張なし").foregroundColor(.secondary)
                }
            }
            InheritedStandardExtensionSection(
                controller: controller,
                releaseFocus: releaseFocus
            )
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
                if item.isEnabled, item.status?.state == .error {
                    Text(item.status?.message ?? "エラー")
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button(item.isEnabled ? "除外" : "追加") {
                releaseFocus()
                controller.use(item.fileName, !item.isEnabled)
            }
            .accessibilityLabel(
                "\(item.fileName)を\(item.isEnabled ? "除外" : "追加")"
            )
        }
    }
}

/// Standard features edited or left out of use when they were managed as
/// extensions, with the way back to the standard ones. Shown only while
/// there are any
struct InheritedStandardExtensionSection: View {
    typealias Item = JavaScriptExtensionClient.InheritedStandardExtension

    @ObservedObject var controller: JavaScriptExtensionSettingsController
    /// Only those of one item of the settings; nil for all
    var fileNames: [String]?
    let releaseFocus: () -> Void

    var body: some View {
        let items = controller.inherited.filter {
            fileNames?.contains($0.fileName) ?? true
        }
        if !items.isEmpty {
            Section("以前の標準拡張") {
                ForEach(items, id: \.fileName) { row(for: $0) }
                if fileNames != nil, let error = controller.updateError {
                    Text(error).foregroundColor(.red)
                }
            }
        }
    }

    private func row(for item: Item) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.title(of: item.fileName))
                Text(item.fileName)
                    .font(.caption)
                    .foregroundColor(.secondary)
                if item.isEnabled, item.status?.state == .error {
                    Text(item.status?.message ?? "エラー")
                        .font(.caption)
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(state(of: item)).foregroundColor(.secondary)
            Button(item.isEnabled ? "標準に切り替え" : "使用") {
                releaseFocus()
                if item.isEnabled {
                    controller.useBundled(item.fileName)
                } else {
                    controller.use(item.fileName, true)
                }
            }
            .help(item.isEnabled ? "編集版をバックアップして標準機能を使用" : "")
            .accessibilityLabel(
                "\(Self.title(of: item.fileName))を"
                    + (item.isEnabled ? "標準に切り替え" : "使用")
            )
        }
    }

    /// An edited script may not read the formats set
    private func state(of item: Item) -> String {
        guard item.isEnabled else { return "除外中" }
        return ["datetime.js", "time.js", "gengou.js"].contains(item.fileName)
            ? "編集版を使用中、書式は未反映"
            : "編集版を使用中"
    }

    private static func title(of fileName: String) -> String {
        switch fileName {
        case "datetime.js": "日付と現在時刻"
        case "time.js": "時刻と時間帯"
        case "gengou.js": "元号"
        case "nendo.js": "年度"
        case "eto.js": "干支"
        case "numeric-tools.js": "計算と数値変換"
        case "nextinput.js": "数字の後の単位"
        case "bookmarks.js": "ブックマークの書式"
        case "external-information.js": "外部情報パネル"
        case "websearch.js": "Web検索"
        default: fileName
        }
    }
}
