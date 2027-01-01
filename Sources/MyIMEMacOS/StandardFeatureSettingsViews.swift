import MyIMECore
import SwiftUI

/// Each format beside an example of it
struct DateTimeSettingsView: View {
    typealias Kind = StandardFeatureSettings.FormatKind

    @ObservedObject var model: DateTimeFormatSettingsModel
    let extensions: JavaScriptExtensionSettingsController
    let releaseFocus: () -> Void
    @FocusState private var focusedRow: UUID?

    var body: some View {
        Form {
            InheritedStandardExtensionSection(
                controller: extensions,
                fileNames: ["datetime.js", "time.js", "gengou.js"],
                releaseFocus: releaseFocus
            )
            Section {
                list(of: .time)
            } header: {
                Text("時刻")
            }
            Section {
                list(of: .date)
            } header: {
                Text("日付")
            }
            Section {
                list(of: .era)
            } header: {
                Text("元号")
            }
            Section {
                list(of: .separator)
            } header: {
                Text("区切り")
            }
            // Shown only while there are any
            if Self.formerKinds.contains(where: { model.isCustomized($0) }) {
                Section {
                    ForEach(Self.formerKinds) { rows(of: $0) }
                } header: {
                    Text("以前の範囲の書式")
                }
            }
        }
        .formStyle(.grouped)
    }

    private static let formerKinds = Kind.allCases.filter(\.isFormer)

    @ViewBuilder
    private func list(of kind: Kind) -> some View {
        rows(of: kind)
        HStack {
            Button("追加") { focusedRow = model.add(to: kind) }
                .disabled(!model.canAdd(kind))
                .accessibilityLabel("\(name(of: kind))を追加")
            Spacer()
            if model.isCustomized(kind) {
                Button("デフォルトに戻す") {
                    releaseFocus()
                    model.reset(kind)
                }
                .accessibilityLabel("\(name(of: kind))をデフォルトに戻す")
            }
        }
    }

    @ViewBuilder
    private func rows(of kind: Kind) -> some View {
        if model.rows[kind] == nil, model.unavailableKinds.contains(kind) {
            SettingsActionRow(
                title: "\(name(of: kind))の読み込み失敗",
                action: "再読み込み",
                perform: model.refresh
            )
        }
        ForEach(model.rows[kind] ?? []) { row($0, of: kind) }
    }

    private func row(
        _ row: DateTimeFormatSettingsModel.Row,
        of kind: Kind
    ) -> some View {
        HStack(spacing: 12) {
            TextField("", text: Binding(
                get: { row.draft },
                set: { model.edit(row.id, of: kind, to: $0) }
            ))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .focused($focusedRow, equals: row.id)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(name(of: kind))
            Text(row.error ?? row.example ?? "")
                .foregroundColor(row.error == nil ? .secondary : .red)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(row.error ?? row.example ?? "")
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                releaseFocus()
                model.delete(row, of: kind)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .disabled(!model.canDelete(row, of: kind))
            .help("削除")
            .accessibilityLabel("\(row.draft)を削除")
        }
    }

    private func name(of kind: Kind) -> String {
        switch kind {
        case .date: "日付の書式"
        case .era: "元号の書式"
        case .time: "時刻の書式"
        case .separator: "区切り"
        case .formerDateRange: "以前の日付期間の書式"
        case .formerTimeRange: "以前の時間帯の書式"
        }
    }
}

/// The page searched, for the external information panel or the web search
struct SearchDestinationSettingsView: View {
    @ObservedObject var model: SearchDestinationSettingsModel
    let extensions: JavaScriptExtensionSettingsController
    let releaseFocus: () -> Void
    @FocusState private var isEditing: Bool

    var body: some View {
        Form {
            Section {
                Picker("参照先", selection: Binding(
                    get: { model.choice },
                    set: {
                        model.choose($0)
                        extensions.refreshInherited()
                    }
                )) {
                    ForEach(model.choices, id: \.self) {
                        Text(title(of: $0)).tag($0)
                    }
                }
                if model.choice == .custom {
                    TextField("URL", text: $model.draft)
                        .focused($isEditing)
                        .onSubmit(model.commit)
                        .onChange(of: isEditing) { isEditing in
                            if !isEditing { model.commit() }
                        }
                    if let error = model.error {
                        Text(error).foregroundColor(.red)
                    }
                }
            } footer: {
                if model.choice == .custom {
                    Text("検索する文字列 %s").foregroundColor(.secondary)
                }
            }
            InheritedStandardExtensionSection(
                controller: extensions,
                fileNames: [model.destination.fileName],
                releaseFocus: releaseFocus
            )
        }
        .formStyle(.grouped)
    }

    private func title(
        of choice: SearchDestinationSettingsModel.Choice
    ) -> String {
        switch choice {
        case .standard:
            model.destination == .webSearch ? "Google" : "Wikipedia"
        case .custom: "URLを指定"
        case .unused: "使用しない"
        }
    }
}
