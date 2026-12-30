@preconcurrency import AppKit
import MyIMECore

private final class TopAlignedSettingsStackView: NSStackView {
    override var isFlipped: Bool { true }
}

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
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.title = "myim設定"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .normal
        panel.minSize = NSSize(width: 480, height: 420)

        let stack = TopAlignedSettingsStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(
            top: 18,
            left: 20,
            bottom: 18,
            right: 20
        )

        addSection("翻訳先言語", to: stack)
        addUsedItems(
            TranslationTargetLanguage.available.map {
                (
                    $0.identifier,
                    $0.name,
                    states.translationLanguageIdentifiers.contains($0.identifier)
                )
            },
            addTitle: "言語を追加",
            add: actions.addTranslationLanguage,
            remove: actions.removeTranslationLanguage,
            target: target,
            to: stack
        )
        if #available(macOS 15.0, *) {
            addButtons([
                ("翻訳言語データを準備", actions.prepareTranslationLanguages)
            ], target: target, to: stack)
        }
        addSection("履歴・学習", to: stack)
        addButtons([
            ("入力履歴を削除", actions.clearInputHistory),
            ("次入力履歴を削除", actions.clearNextInputHistory)
        ], target: target, to: stack)

        addSection("権限・同意", to: stack)
        addButtons([
            ("権限・同意の管理", actions.manageConsents)
        ], target: target, to: stack)

        addSection("ブックマーク", to: stack)
        addButtons([
            ("Chromeブックマーク同期をセットアップ", actions.setUpChromeBookmarks)
        ], target: target, to: stack)
        addSection("辞書管理", to: stack)
        addButtons([
            ("使用するmacOS辞書", actions.configureSystemDictionaries),
            ("SKK辞書をインポート", actions.importSKKDictionary),
            ("TKGJE基本辞書を更新", actions.updateBasicDictionary)
        ], target: target, to: stack)
        addUsedItems(
            states.importedDictionaries.map {
                (
                    $0.filename,
                    $0.filename.hasSuffix(".tsv")
                        ? String($0.filename.dropLast(4))
                        : $0.filename,
                    $0.isEnabled
                )
            },
            addTitle: "インポート済み辞書を追加",
            add: actions.addImportedDictionary,
            remove: actions.removeImportedDictionary,
            target: target,
            to: stack
        )
        addSection("候補フィルター", to: stack)
        addButtons([
            ("CJKVI IDSデータをダウンロード", actions.downloadCandidateFilterIDS),
            ("データフォルダを開く", actions.openCandidateFilterIDSDirectory)
        ], target: target, to: stack)
        addSection("操作", to: stack)
        addButtons([
            ("ショートカットキーを変更", actions.configureShortcuts)
        ], target: target, to: stack)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        stack.frame = NSRect(x: 0, y: 0, width: 520, height: 1)
        stack.layoutSubtreeIfNeeded()
        stack.frame.size = NSSize(
            width: 520,
            height: stack.fittingSize.height
        )
        stack.autoresizingMask = [.width]
        scrollView.documentView = stack
        panel.contentView = scrollView
        panel.layoutIfNeeded()
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        return panel
    }

    private static func addSection(_ title: String, to stack: NSStackView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        stack.addArrangedSubview(label)
    }

    private static func addButtons(
        _ definitions: [(String, Selector)],
        target: AnyObject,
        to stack: NSStackView
    ) {
        for (title, selector) in definitions {
            stack.addArrangedSubview(
                NSButton(title: title, target: target, action: selector)
            )
        }
    }

    /// The items in use, each with a button that leaves it out, and under
    /// them a menu of the others to add
    private static func addUsedItems(
        _ items: [(identifier: String, title: String, isUsed: Bool)],
        addTitle: String,
        add: Selector,
        remove: Selector,
        target: AnyObject,
        to stack: NSStackView
    ) {
        for item in items where item.isUsed {
            let label = NSTextField(labelWithString: item.title)
            label.lineBreakMode = .byTruncatingMiddle
            label.widthAnchor.constraint(equalToConstant: 240).isActive = true
            let button = NSButton(title: "除外", target: target, action: remove)
            button.identifier = NSUserInterfaceItemIdentifier(item.identifier)
            button.setAccessibilityLabel("\(item.title)を除外")
            let row = NSStackView(views: [label, button])
            row.orientation = .horizontal
            row.spacing = 8
            stack.addArrangedSubview(row)
        }
        let others = items.filter { !$0.isUsed }
        guard !others.isEmpty else { return }
        let popup = NSPopUpButton(frame: .zero, pullsDown: true)
        popup.menu?.addItem(NSMenuItem(
            title: addTitle,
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
        stack.addArrangedSubview(popup)
    }

}
