import SwiftUI
import MyIMECore

/// What is set on the left and its operation on the right. The button shows
/// only the operation; its accessibility label also says what it applies to
struct SettingsActionRow: View {
    let title: String
    var detail: String?
    let action: String
    var isDestructive = false
    var isDisabled = false
    let perform: () -> Void

    var body: some View {
        HStack {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(title)
            Spacer()
            if let detail {
                Text(detail).foregroundColor(.secondary)
            }
            Button(role: isDestructive ? .destructive : nil, action: perform) {
                if isDestructive, !isDisabled {
                    Text(action).foregroundColor(.red)
                } else {
                    Text(action)
                }
            }
            .disabled(isDisabled)
            .accessibilityLabel("\(title)を\(action)")
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        List(
            SettingsItem.allCases,
            selection: Binding<SettingsItem?>(
                get: { model.selection },
                set: { if let item = $0 { model.selection = item } }
            )
        ) {
            Label($0.title, systemImage: $0.symbolName)
        }
        .listStyle(.sidebar)
        .accessibilityLabel("設定項目")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: model.actions.showStatus) {
                Label("診断情報", systemImage: "info.circle")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }
}

/// The settings of one item
struct SettingsDetail: View {
    let item: SettingsItem
    let model: SettingsModel

    var body: some View {
        switch item {
        case .translation: TranslationSettingsView(model: model)
        case .shortcuts: ShortcutSettingsView(model: model)
        case .applications: ApplicationSettingsView(model: model)
        case .systemDictionaries: SystemDictionarySettingsView(model: model)
        case .skkDictionaries: SKKDictionarySettingsView(model: model)
        case .candidateFilter: CandidateFilterSettingsView(model: model)
        case .dateTime:
            DateTimeSettingsView(
                model: model.dateTimeFormats,
                extensions: model.extensions,
                releaseFocus: { model.releaseFocus() }
            )
        case .externalInformation, .webSearch:
            SearchDestinationSettingsView(
                model: item == .webSearch
                    ? model.webSearch
                    : model.externalInformation,
                extensions: model.extensions,
                releaseFocus: { model.releaseFocus() }
            )
        case .extensions:
            JavaScriptExtensionSettingsView(
                controller: model.extensions,
                confirmUpdates: { model.confirmExtensionUpdates() },
                releaseFocus: { model.releaseFocus() }
            )
        case .chromeSync: ChromeSyncSettingsView(model: model)
        case .inputHistory: InputHistorySettingsView(model: model)
        case .nextInputHistory: NextInputHistorySettingsView(model: model)
        case .consents:
            ConsentSettingsView(
                controller: model.consents,
                releaseFocus: { model.releaseFocus() }
            )
        }
    }
}

private struct TranslationSettingsView: View {
    @ObservedObject var model: SettingsModel

    /// Every language stays in its place whether selected or not
    private let rows: [[TranslationTargetLanguage]] = {
        let languages = TranslationTargetLanguage.available
        return stride(from: 0, to: languages.count, by: 2).map {
            Array(languages[$0..<min($0 + 2, languages.count)])
        }
    }()

    var body: some View {
        Form {
            Section {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                    ForEach(rows, id: \.first?.identifier) { row in
                        GridRow {
                            ForEach(row, id: \.identifier) { language in
                                Toggle(language.name, isOn: isUsed(language))
                                    .toggleStyle(.checkbox)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
            }
            if !model.unpreparedLanguages.isEmpty {
                Section("言語データが必要") {
                    ForEach(model.unpreparedLanguages) { language in
                        SettingsActionRow(
                            title: TranslationTargetLanguage
                                .language(forIdentifier: language.id)?.name
                                ?? language.id,
                            action: "準備"
                        ) { model.prepareLanguage(language) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func isUsed(_ language: TranslationTargetLanguage) -> Binding<Bool> {
        Binding(
            get: { model.translationLanguages.contains(language.identifier) },
            set: { model.useTranslationLanguage(language.identifier, $0) }
        )
    }
}

private struct ApplicationSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingsActionRow(
                    title: "新しいアプリ",
                    action: "追加",
                    perform: model.actions.addApplications
                )
            }
            ForEach(model.applicationExclusions.applications) { application in
                Section {
                    row(application)
                    LabeledContent("無効にする機能") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(ApplicationFeature.allCases) {
                                toggle($0, in: application)
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ application: ApplicationExclusion) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: model.applicationIcon(application.id))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            SettingsActionRow(
                title: application.name,
                action: "登録解除"
            ) {
                model.releaseFocus()
                model.removeApplication(application.id)
            }
        }
    }

    private func toggle(
        _ feature: ApplicationFeature,
        in application: ApplicationExclusion
    ) -> some View {
        Toggle(feature.title, isOn: Binding(
            get: { model.disables(feature, in: application.id) },
            set: { model.disable(feature, in: application.id, $0) }
        ))
        .toggleStyle(.checkbox)
        .accessibilityLabel("\(application.name)で\(feature.title)を無効にする")
    }
}

private struct SystemDictionarySettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let names = model.systemDictionaries
        // A List, whose rows can be dragged
        List {
            if names.isEmpty {
                Text("利用可能な辞書なし").foregroundColor(.secondary)
            }
            ForEach(names, id: \.self) {
                SystemDictionaryRow(model: model, name: $0)
            }
            .onMove { source, offset in
                var names = names
                names.move(fromOffsets: source, toOffset: offset)
                model.reorderSystemDictionaries(names)
            }
        }
        .listStyle(.inset)
    }
}

/// Observes the model itself, so that a row whose name is the same is still
/// updated. It has no content shape or gesture of its own, which could come
/// between the mouse and the checkbox or the dragging by the list
private struct SystemDictionaryRow: View {
    @ObservedObject var model: SettingsModel
    let name: String

    var body: some View {
        HStack(spacing: 8) {
            Toggle(name, isOn: Binding(
                get: { model.usesSystemDictionary(name) },
                set: { model.useSystemDictionary(name, $0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            // In place of dragging with assistive technologies
            .accessibilityAction(named: "上へ") { move(by: -1) }
            .accessibilityAction(named: "下へ") { move(by: 1) }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name)
                    .accessibilityHidden(true)
                Text(model.systemDictionaryDescriptions[name] ?? "辞書")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            // Dragged by the list, as the rest of the row
            Image(systemName: "line.3.horizontal")
                .foregroundColor(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private func move(by offset: Int) {
        var names = model.systemDictionaries
        guard let index = names.firstIndex(of: name),
              names.indices.contains(index + offset) else { return }
        names.swapAt(index, index + offset)
        model.reorderSystemDictionaries(names)
    }
}

private struct SKKDictionarySettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingsActionRow(
                    title: "新しいSKK辞書",
                    action: "インポート",
                    perform: model.actions.importSKKDictionaries
                )
            }
            if !model.importedDictionaries.isEmpty {
                Section {
                    ForEach(model.importedDictionaries, id: \.filename) {
                        row($0)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ dictionary: ImportedDictionaryChecklistItem) -> some View {
        let filename = dictionary.filename
        let name = filename.hasSuffix(".tsv")
            ? String(filename.dropLast(4))
            : filename
        return HStack {
            Toggle(isOn: Binding(
                get: { model.usesImportedDictionary(filename) },
                set: { model.useImportedDictionary(filename, $0) }
            )) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(name)
            }
            .toggleStyle(.checkbox)
            Spacer(minLength: 0)
        }
    }
}

private struct CandidateFilterSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                SettingsActionRow(
                    title: "CJKVI IDSデータ",
                    detail: detail,
                    action: model.idsDownloadDate == nil ? "ダウンロード" : "更新",
                    isDisabled: model.isDownloadingIDS,
                    perform: model.actions.downloadIDS
                )
                SettingsActionRow(
                    title: "データフォルダ",
                    action: "開く",
                    perform: model.actions.openIDSDirectory
                )
            }
        }
        .formStyle(.grouped)
    }

    private var detail: String {
        if model.isDownloadingIDS { return "ダウンロード中" }
        return model.idsDownloadDate.map(SettingsDate.text) ?? "未取得"
    }
}

private struct ChromeSyncSettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section("最終同期") {
                LabeledContent("ブックマーク", value: text(model.bookmarkSync))
                LabeledContent("閲覧履歴", value: text(model.historySync))
            }
            // Offered whatever was synced: the extension is added to each
            // Chrome profile, and whether Chrome still has it is not known
            Section {
                SettingsActionRow(
                    title: "Chrome拡張機能",
                    action: model.bookmarkSync == nil
                        ? "セットアップ"
                        : "再セットアップ",
                    perform: model.actions.setUpChromeSync
                )
            } footer: {
                Text("Chromeのプロファイルごとに追加が必要")
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func text(_ state: SettingsModel.SyncState?) -> String {
        guard let state else { return "同期データなし" }
        let date = SettingsDate.text(state.lastSync)
        return state.profileCount == 1
            ? date
            : "\(date)（\(state.profileCount)プロファイル）"
    }
}

private struct InputHistorySettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            SettingsActionRow(
                title: "入力履歴",
                detail: model.inputHistoryCount == 0
                    ? "履歴なし"
                    : "\(model.inputHistoryCount)件",
                action: "削除",
                isDestructive: true,
                isDisabled: model.inputHistoryCount == 0
            ) {
                model.releaseFocus()
                model.clearInputHistory()
            }
        }
        .formStyle(.grouped)
    }
}

private struct NextInputHistorySettingsView: View {
    let model: SettingsModel

    var body: some View {
        Form {
            SettingsActionRow(
                title: "次入力履歴",
                action: "削除",
                isDestructive: true
            ) {
                model.releaseFocus()
                model.actions.clearNextInputHistory()
            }
        }
        .formStyle(.grouped)
    }
}

private enum SettingsDate {
    static func text(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }
}
