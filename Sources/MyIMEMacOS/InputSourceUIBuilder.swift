@preconcurrency import AppKit
import MyIMECore

enum InputSourceMenuBuilder {
    struct Actions {
        let openSettings: Selector
        let openJavaScriptExtensionDirectory: Selector
        let openCandidateFilterIDSDirectory: Selector
        let manageJavaScriptExtensions: Selector
        let showStatus: Selector
    }

    static func make(actions: Actions) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        addAction(
            title: "myim設定",
            selector: actions.openSettings,
            to: menu
        )
        menu.addItem(.separator())
        addAction(
            title: "JavaScript拡張を管理",
            selector: actions.manageJavaScriptExtensions,
            to: menu
        )
        addAction(
            title: "JavaScript拡張フォルダを開く",
            selector: actions.openJavaScriptExtensionDirectory,
            to: menu
        )
        menu.addItem(.separator())
        addAction(
            title: "候補フィルターデータフォルダを開く",
            selector: actions.openCandidateFilterIDSDirectory,
            to: menu
        )
        menu.addItem(.separator())
        addAction(
            title: "状態を確認",
            selector: actions.showStatus,
            to: menu
        )
        return menu
    }

    private static func addAction(
        title: String,
        selector: Selector,
        keyEquivalent: String = "",
        modifierMask: NSEvent.ModifierFlags = [],
        to menu: NSMenu
    ) {
        let item = NSMenuItem(
            title: title,
            action: selector,
            keyEquivalent: keyEquivalent
        )
        item.target = nil
        item.isEnabled = true
        item.keyEquivalentModifierMask = modifierMask
        menu.addItem(item)
    }
}

enum SettingsWindowBuilder {
    struct ImportedDictionaryState {
        let filename: String
        let isEnabled: Bool
    }

    struct FeatureStates {
        let translationLanguageIdentifiers: Set<String>
        let importedDictionaries: [ImportedDictionaryState]
    }

    struct Actions {
        let prepareTranslationLanguages: Selector
        let addTranslationLanguage: Selector
        let removeTranslationLanguage: Selector
        let manageConsents: Selector
        let clearNextInputHistory: Selector
        let clearInputHistory: Selector
        let configureSystemDictionaries: Selector
        let configureShortcuts: Selector
        let setUpChromeBookmarks: Selector
        let importSKKDictionary: Selector
        let addImportedDictionary: Selector
        let removeImportedDictionary: Selector
        let updateBasicDictionary: Selector
        let downloadCandidateFilterIDS: Selector
        let openCandidateFilterIDSDirectory: Selector
    }

    static func make(
        target: AnyObject,
        states: FeatureStates,
        actions: Actions
    ) -> NSPanel {
        let contentRect = NSRect(x: 0, y: 0, width: 640, height: 460)
        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "myim設定"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.minSize = NSSize(width: 540, height: 360)
        panel.autorecalculatesKeyViewLoop = true

        let content = SettingsContentView(frame: contentRect) {
            groups(of: $0, target: target, states: states, actions: actions)
        }
        panel.contentView = content
        panel.initialFirstResponder = content.initialFocusView
        panel.layoutIfNeeded()
        return panel
    }

    private static func groups(
        of category: SettingsCategory,
        target: AnyObject,
        states: FeatureStates,
        actions: Actions
    ) -> [NSView] {
        func row(
            _ title: String,
            _ action: String,
            _ selector: Selector,
            isDestructive: Bool = false
        ) -> NSView {
            SettingsRows.row(title, control: button(
                action,
                for: title,
                selector: selector,
                target: target,
                isDestructive: isDestructive
            ))
        }

        switch category {
        case .translation:
            var groups = usedItems(
                TranslationTargetLanguage.available.map {
                    (
                        $0.identifier,
                        $0.name,
                        states.translationLanguageIdentifiers.contains($0.identifier)
                    )
                },
                title: "使用中の言語",
                othersTitle: "他の言語",
                add: actions.addTranslationLanguage,
                remove: actions.removeTranslationLanguage,
                target: target
            )
            if #available(macOS 15.0, *) {
                groups.append(SettingsRows.group(rows: [
                    row("翻訳言語データ", "準備", actions.prepareTranslationLanguages)
                ]))
            }
            return groups
        case .history:
            return [SettingsRows.group(rows: [
                row("入力履歴", "削除", actions.clearInputHistory, isDestructive: true),
                row("次入力履歴", "削除", actions.clearNextInputHistory, isDestructive: true)
            ])]
        case .consents:
            return [SettingsRows.group(rows: [
                row("権限・同意", "管理", actions.manageConsents)
            ])]
        case .bookmarks:
            return [SettingsRows.group(rows: [
                row("Chromeブックマーク同期", "セットアップ", actions.setUpChromeBookmarks)
            ])]
        case .dictionaries:
            let sources = SettingsRows.group(rows: [
                row("macOS辞書", "選択", actions.configureSystemDictionaries),
                row("TKGJE基本辞書", "更新", actions.updateBasicDictionary),
                row("SKK辞書", "インポート", actions.importSKKDictionary)
            ])
            return [sources] + usedItems(
                states.importedDictionaries.map {
                    (
                        $0.filename,
                        $0.filename.hasSuffix(".tsv")
                            ? String($0.filename.dropLast(4))
                            : $0.filename,
                        $0.isEnabled
                    )
                },
                title: "使用中の辞書",
                othersTitle: "他のインポート済み辞書",
                add: actions.addImportedDictionary,
                remove: actions.removeImportedDictionary,
                target: target
            )
        case .candidateFilter:
            return [SettingsRows.group(rows: [
                row("CJKVI IDSデータ", "ダウンロード", actions.downloadCandidateFilterIDS),
                row("データフォルダ", "開く", actions.openCandidateFilterIDSDirectory)
            ])]
        case .controls:
            return [SettingsRows.group(rows: [
                row("ショートカットキー", "変更", actions.configureShortcuts)
            ])]
        }
    }

    /// The button shows only the action; its row, and its accessibility
    /// label, say what the action applies to
    private static func button(
        _ action: String,
        for title: String,
        selector: Selector,
        target: AnyObject,
        isDestructive: Bool = false
    ) -> NSButton {
        let button = NSButton(title: action, target: target, action: selector)
        button.setAccessibilityLabel("\(title)を\(action)")
        if isDestructive {
            button.hasDestructiveAction = true
            // Outside an alert the above need not change how it looks
            button.attributedTitle = NSAttributedString(
                string: action,
                attributes: [
                    .foregroundColor: NSColor.systemRed,
                    .font: button.font ?? .systemFont(ofSize: NSFont.systemFontSize)
                ]
            )
        }
        return button
    }

    /// The items in use, each with a button that leaves it out, and under
    /// them a menu of the others to add
    private static func usedItems(
        _ items: [(identifier: String, title: String, isUsed: Bool)],
        title: String,
        othersTitle: String,
        add: Selector,
        remove: Selector,
        target: AnyObject
    ) -> [NSView] {
        guard !items.isEmpty else { return [] }
        var rows: [NSView] = []
        for item in items where item.isUsed {
            let removeButton = button(
                "除外",
                for: item.title,
                selector: remove,
                target: target
            )
            removeButton.identifier = NSUserInterfaceItemIdentifier(item.identifier)
            rows.append(SettingsRows.row(item.title, control: removeButton))
        }
        let others = items.filter { !$0.isUsed }
        if !others.isEmpty {
            let popup = NSPopUpButton(frame: .zero, pullsDown: true)
            popup.setAccessibilityLabel("\(othersTitle)を追加")
            popup.menu?.addItem(NSMenuItem(
                title: "追加",
                action: nil,
                keyEquivalent: ""
            ))
            for other in others {
                let item = NSMenuItem(
                    title: other.title,
                    action: add,
                    keyEquivalent: ""
                )
                item.target = target
                item.representedObject = other.identifier
                popup.menu?.addItem(item)
            }
            // As wide as 追加, not as the longest name in the menu
            popup.widthAnchor.constraint(equalToConstant: 80).isActive = true
            rows.append(SettingsRows.row(othersTitle, control: popup))
        }
        return [SettingsRows.group(title: title, rows: rows)]
    }
}
