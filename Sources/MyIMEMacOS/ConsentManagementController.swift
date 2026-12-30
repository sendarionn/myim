import AppKit
import SwiftUI
import MyIMECore

/// What the features that watch other applications or use the clipboard were
/// agreed to, each apart, with the permissions of macOS they still lack.
/// Consent is given and taken back here; the permissions, which the features
/// share, are only ever asked for
final class ConsentManagementController: ObservableObject {
    enum Feature: Int, CaseIterable, Identifiable {
        case passwordRecovery
        case bracket
        case reconversion

        var id: Self { self }

        var title: String {
            switch self {
            case .passwordRecovery: "パスワード入力後の自動復帰"
            case .bracket: "クリップボードを使う括弧囲み"
            case .reconversion: "クリップボードを使う再変換"
            }
        }

        var explanation: String {
            let clipboard = "クリップボードは終わった後に元へ戻すが、同期や履歴を残すアプリには内容が一時的に見えることがある。"
            return switch self {
            case .passwordRecovery:
                "パスワード欄で英字キーボードへ切り替わった後、通常の入力欄へ移るとmyimを選び直す。切り替わっている間だけ、前面のアプリの入力欄の種類を確認する。"
            case .bracket:
                "選択文字列を取得できないアプリで、選択範囲をコピーし、括弧を付けて貼り付ける。" + clipboard
            case .reconversion:
                "選択文字列を取得できないアプリで、選択範囲をコピーし、確定した候補を貼り付けて置き換える。" + clipboard
            }
        }

        var purpose: SelectionBracketClipboardRoute.Purpose? {
            switch self {
            case .passwordRecovery: nil
            case .bracket: .bracket
            case .reconversion: .reconversion
            }
        }
    }

    struct State: Equatable {
        let consent: Bool?
        let missingPermissions: [String]

        var description: String {
            let state = switch consent {
            case nil: "同意：未確認"
            case true?: "同意：許可"
            case false?: "同意：拒否"
            }
            return missingPermissions.isEmpty
                ? state
                : state + "、不足している権限：" + missingPermissions.joined(separator: "・")
        }
    }

    @Published private(set) var states: [Feature: State] = [:]

    private let settings = InputFeatureSettings()
    /// Ends what is under way for a purpose whose consent was taken back
    private let onClipboardConsentRevoked:
        (SelectionBracketClipboardRoute.Purpose) -> Void

    init(
        onClipboardConsentRevoked: @escaping (
            SelectionBracketClipboardRoute.Purpose
        ) -> Void
    ) {
        self.onClipboardConsentRevoked = onClipboardConsentRevoked
    }

    /// Also back from System Settings, where a permission may have changed
    func refresh() {
        PasswordInputSourceRecoveryController.shared.refreshConfiguration()
        update()
    }

    func allow(_ feature: Feature) {
        if let purpose = feature.purpose {
            SelectionBracketClipboardRoute.setConsent(
                true,
                for: purpose,
                settings: settings
            )
            SelectionBracketClipboardRoute.requestPermissions(for: purpose)
        } else {
            PasswordInputSourceRecoveryController.shared.setConsent(true)
        }
        update()
    }

    func revoke(_ feature: Feature) {
        if let purpose = feature.purpose {
            SelectionBracketClipboardRoute.setConsent(
                false,
                for: purpose,
                settings: settings
            )
            onClipboardConsentRevoked(purpose)
        } else {
            PasswordInputSourceRecoveryController.shared.setConsent(false)
        }
        update()
    }

    func requestPermissions(for feature: Feature) {
        if let purpose = feature.purpose {
            SelectionBracketClipboardRoute.requestPermissions(for: purpose)
        } else {
            PasswordInputSourceRecoveryController.shared
                .requestAccessibilityAuthorization()
        }
        update()
    }

    private func update() {
        let current = Dictionary(uniqueKeysWithValues: Feature.allCases.map {
            ($0, State(
                consent: consent(for: $0),
                missingPermissions: SelectionBracketClipboardRoute
                    .missingPermissions(forClipboard: $0.purpose != nil)
            ))
        })
        if current != states { states = current }
    }

    private func consent(for feature: Feature) -> Bool? {
        guard let purpose = feature.purpose else {
            return settings.passwordInputSourceRecoveryConsent
        }
        return SelectionBracketClipboardRoute.consent(
            for: purpose,
            settings: settings
        )
    }
}

struct ConsentSettingsView: View {
    @ObservedObject var controller: ConsentManagementController
    /// Takes the focus off a button that is replaced by another
    let releaseFocus: () -> Void

    var body: some View {
        Form {
            ForEach(ConsentManagementController.Feature.allCases) { feature in
                if let state = controller.states[feature] {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(feature.title)
                                .font(.headline)
                            Text(feature.explanation)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(state.description)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                buttons(for: feature, state: state)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func buttons(
        for feature: ConsentManagementController.Feature,
        state: ConsentManagementController.State
    ) -> some View {
        if state.consent == true {
            button("同意を撤回", for: feature) { controller.revoke(feature) }
            if !state.missingPermissions.isEmpty {
                button("権限を要求", for: feature) {
                    controller.requestPermissions(for: feature)
                }
            }
        } else {
            button("許可", for: feature) { controller.allow(feature) }
            if state.consent == nil {
                button("拒否", for: feature) { controller.revoke(feature) }
            }
        }
    }

    private func button(
        _ title: String,
        for feature: ConsentManagementController.Feature,
        perform: @escaping () -> Void
    ) -> some View {
        Button(title) {
            releaseFocus()
            perform()
        }
        .accessibilityLabel("\(feature.title)：\(title)")
    }
}
