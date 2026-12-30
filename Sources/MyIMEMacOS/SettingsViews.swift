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

private struct SystemDictionarySettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let used = model.usedSystemDictionaries
        let unused = model.unusedSystemDictionaries
        Form {
            if model.availableSystemDictionaries.isEmpty {
                Text("利用可能な辞書なし").foregroundColor(.secondary)
            }
            if !used.isEmpty {
                Section("使用中（表示順）") {
                    ForEach(used, id: \.self) { name in
                        HStack {
                            nameText(name)
                            Spacer()
                            moveButton("上へ", "chevron.up", name, by: -1)
                                .disabled(name == used.first)
                            moveButton("下へ", "chevron.down", name, by: 1)
                                .disabled(name == used.last)
                            Button("除外") {
                                model.releaseFocus()
                                model.useSystemDictionary(name, false)
                            }
                            .accessibilityLabel("\(name)を除外")
                        }
                    }
                }
            }
            if !unused.isEmpty {
                Section("未使用") {
                    ForEach(unused, id: \.self) { name in
                        HStack {
                            nameText(name)
                            Spacer()
                            Button("追加") {
                                model.releaseFocus()
                                model.useSystemDictionary(name, true)
                            }
                            .accessibilityLabel("\(name)を追加")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func nameText(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
            Text(model.systemDictionaryDescriptions[name] ?? "辞書")
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    private func moveButton(
        _ title: String,
        _ symbolName: String,
        _ name: String,
        by offset: Int
    ) -> some View {
        Button {
            model.moveSystemDictionary(name, by: offset)
        } label: {
            Image(systemName: symbolName)
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel("\(name)を\(title)")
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
            section("使用中", action: "除外", isEnabled: true)
            section("未使用", action: "追加", isEnabled: false)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func section(
        _ title: String,
        action: String,
        isEnabled: Bool
    ) -> some View {
        let dictionaries = model.importedDictionaries
            .filter { $0.isEnabled == isEnabled }
        if !dictionaries.isEmpty {
            Section(title) {
                ForEach(dictionaries, id: \.filename) { dictionary in
                    SettingsActionRow(
                        title: dictionary.filename.hasSuffix(".tsv")
                            ? String(dictionary.filename.dropLast(4))
                            : dictionary.filename,
                        action: action
                    ) {
                        model.releaseFocus()
                        model.useImportedDictionary(dictionary.filename, !isEnabled)
                    }
                }
            }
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
