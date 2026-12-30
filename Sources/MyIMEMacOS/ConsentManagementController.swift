import AppKit
import MyIMECore

/// Lists what the features that watch other applications or use the
/// clipboard were agreed to, each apart, with the permissions of macOS they
/// still lack. Consent is given and taken back here; the permissions, which
/// the features share, are only ever asked for
final class ConsentManagementController: NSObject, NSWindowDelegate {
    private enum Feature: Int, CaseIterable {
        case passwordRecovery
        case bracket
        case reconversion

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

    private static let textWidth: CGFloat = 440

    private let settings = InputFeatureSettings()
    private var panel: NSPanel?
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

    func show() {
        let isNew = panel == nil
        let panel = panel ?? makePanel()
        self.panel = panel
        render()
        if isNew { panel.center() }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Back from System Settings, where a permission may have changed
    func windowDidBecomeKey(_ notification: Notification) {
        PasswordInputSourceRecoveryController.shared.refreshConfiguration()
        // Rows that say the same stay, so the click that brought the window
        // forward still reaches its button
        if renderedStates != states { render() }
    }

    private struct State: Equatable {
        let consent: Bool?
        let missingPermissions: [String]
    }

    private var renderedStates: [State] = []

    private var states: [State] {
        Feature.allCases.map {
            State(
                consent: consent(for: $0),
                missingPermissions: missingPermissions(for: $0)
            )
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "権限・同意の管理"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        return panel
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

    private func missingPermissions(for feature: Feature) -> [String] {
        SelectionBracketClipboardRoute.missingPermissions(
            forClipboard: feature.purpose != nil
        )
    }

    private func render() {
        guard let panel else { return }
        renderedStates = states
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        for feature in Feature.allCases {
            addRow(for: feature, to: stack)
        }
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.setFrameTopLeftPoint(topLeft)
    }

    private func addRow(for feature: Feature, to stack: NSStackView) {
        let consent = consent(for: feature)
        let missing = missingPermissions(for: feature)

        let title = NSTextField(labelWithString: feature.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(title)

        let explanation = NSTextField(
            wrappingLabelWithString: feature.explanation
        )
        explanation.isSelectable = false
        explanation.preferredMaxLayoutWidth = Self.textWidth
        explanation.widthAnchor
            .constraint(equalToConstant: Self.textWidth).isActive = true
        stack.addArrangedSubview(explanation)

        var state = switch consent {
        case nil: "同意：未確認"
        case true?: "同意：許可"
        case false?: "同意：拒否"
        }
        if !missing.isEmpty {
            state += "、不足している権限：" + missing.joined(separator: "・")
        }
        let status = NSTextField(wrappingLabelWithString: state)
        status.isSelectable = false
        status.textColor = .secondaryLabelColor
        status.preferredMaxLayoutWidth = Self.textWidth
        stack.addArrangedSubview(status)

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        if consent == true {
            buttons.addArrangedSubview(button(
                "同意を撤回", #selector(revoke(_:)), for: feature
            ))
            if !missing.isEmpty {
                buttons.addArrangedSubview(button(
                    "権限を要求", #selector(requestPermissions(_:)), for: feature
                ))
            }
        } else {
            buttons.addArrangedSubview(button(
                "許可", #selector(allow(_:)), for: feature
            ))
            if consent == nil {
                buttons.addArrangedSubview(button(
                    "拒否", #selector(revoke(_:)), for: feature
                ))
            }
        }
        stack.addArrangedSubview(buttons)
        stack.setCustomSpacing(20, after: buttons)
    }

    private func button(
        _ title: String,
        _ action: Selector,
        for feature: Feature
    ) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.tag = feature.rawValue
        button.setAccessibilityLabel("\(feature.title)：\(title)")
        return button
    }

    @objc
    private func allow(_ sender: NSButton) {
        guard let feature = Feature(rawValue: sender.tag) else { return }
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
        renderAfterAction()
    }

    @objc
    private func revoke(_ sender: NSButton) {
        guard let feature = Feature(rawValue: sender.tag) else { return }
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
        renderAfterAction()
    }

    @objc
    private func requestPermissions(_ sender: NSButton) {
        guard let feature = Feature(rawValue: sender.tag) else { return }
        if let purpose = feature.purpose {
            SelectionBracketClipboardRoute.requestPermissions(for: purpose)
        } else {
            PasswordInputSourceRecoveryController.shared
                .requestAccessibilityAuthorization()
        }
        renderAfterAction()
    }

    /// The button pressed is replaced only once its action has ended
    private func renderAfterAction() {
        DispatchQueue.main.async { [weak self] in self?.render() }
    }
}
