@preconcurrency import AppKit

enum InputSourceMenuBuilder {
    /// The panels with their shortcuts as they are set now, then the
    /// settings. Each panel has a selector of its own, since the input menu
    /// is shown by another process and only the selector is sent back
    static func make(
        panels: [(feature: MyIMFeatureShortcut, selector: Selector)],
        openSettings: Selector
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for panel in panels {
            let item = item(title: panel.feature.title, selector: panel.selector)
            // Shows the shortcut beside the name; the menu is not in the
            // menu bar of the application, so the key itself still goes to
            // the input method
            let shortcut = panel.feature.shortcut
            item.allowsAutomaticKeyEquivalentLocalization = false
            item.keyEquivalent = shortcut.menuKeyEquivalent
            item.keyEquivalentModifierMask = shortcut.modifiers
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(item(title: "設定", selector: openSettings))
        return menu
    }

    private static func item(title: String, selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = nil
        item.isEnabled = true
        return item
    }
}

private extension MyIMShortcut {
    /// The key as a menu item takes it
    var menuKeyEquivalent: String {
        let functionKeys = [
            "left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey,
            "down": NSDownArrowFunctionKey, "up": NSUpArrowFunctionKey,
            "f1": NSF1FunctionKey, "f2": NSF2FunctionKey,
            "f3": NSF3FunctionKey, "f4": NSF4FunctionKey,
            "f5": NSF5FunctionKey, "f6": NSF6FunctionKey,
            "f7": NSF7FunctionKey, "f8": NSF8FunctionKey,
            "f9": NSF9FunctionKey, "f10": NSF10FunctionKey,
            "f11": NSF11FunctionKey, "f12": NSF12FunctionKey
        ]
        if let code = functionKeys[key], let scalar = UnicodeScalar(code) {
            return String(Character(scalar))
        }
        switch key {
        case "return": return "\r"
        case "tab": return "\t"
        case "space": return " "
        case "delete": return "\u{8}"
        case "escape": return "\u{1B}"
        default: return key
        }
    }
}
