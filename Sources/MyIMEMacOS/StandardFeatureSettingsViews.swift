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
            ForEach(Kind.allCases) { section($0) }
        }
        .formStyle(.grouped)
    }

    private func section(_ kind: Kind) -> some View {
        Section {
            if model.rows[kind] == nil, model.unavailableKinds.contains(kind) {
                SettingsActionRow(
                    title: "書式の読み込み失敗",
                    action: "再読み込み",
                    perform: model.refresh
                )
            }
            ForEach(model.rows[kind] ?? []) { row($0, of: kind) }
            HStack {
                Button("追加") { focusedRow = model.add(to: kind) }
                    .disabled(!model.canAdd(kind))
                    .accessibilityLabel("\(title(of: kind))の書式を追加")
                Spacer()
                if model.isCustomized(kind) {
                    Button("デフォルトに戻す") {
                        releaseFocus()
                        model.reset(kind)
                    }
                    .accessibilityLabel("\(title(of: kind))の書式をデフォルトに戻す")
                }
            }
        } header: {
            Text(title(of: kind))
        } footer: {
            Text(symbols(of: kind)).foregroundColor(.secondary)
        }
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
            .accessibilityLabel("\(title(of: kind))の書式")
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

    private func title(of kind: Kind) -> String {
        switch kind {
        case .date: "日付"
        case .currentTime: "現在時刻"
        case .time: "時刻"
        case .dateRange: "日付期間"
        case .timeRange: "時間帯"
        case .era: "元号"
        }
    }

    private func symbols(of kind: Kind) -> String {
        switch kind {
        case .date:
            "年 YYYY・YY、月 MM・M、日 DD・D、曜日 E"
        case .currentTime:
            "時 HH・H、分 mm・m、秒 ss・s"
        case .time:
            "時 HH・H、分 mm・m、「半」は30分だけ、分なしは正時だけ"
        case .dateRange:
            "日付と同じ記号、同じ単位の2回目から終了日"
        case .timeRange:
            "時刻と同じ記号、同じ単位の2回目から終了時刻"
        case .era:
            "元号 G、略称 A、年 YY・Y"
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
