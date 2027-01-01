import AppKit
import MyIMECore

enum MyIMFeatureShortcut: String, CaseIterable {
    case candidateFilter
    case calendar
    case time
    case emoji
    case bookmarks
    case dictionaryRegistration
    case webSearch
    case externalInformation
    case selectionBracket
    case reconversion
    case inputHistory
    case map
    /// The macOS service that registers selected text, kept in the
    /// Services settings rather than myim's own (`SelectionServiceShortcutStore`)
    case selectionRegistration

    var title: String {
        switch self {
        case .candidateFilter: "候補フィルター"
        case .calendar: "カレンダー"
        case .time: "時刻"
        case .emoji: "絵文字"
        case .bookmarks: "ブラウザ履歴・ブックマーク"
        case .dictionaryRegistration: "辞書登録"
        case .webSearch: "Web検索"
        case .externalInformation: "外部ページ"
        case .selectionBracket: "選択文字列を括弧で囲む"
        case .reconversion: "再変換"
        case .inputHistory: "入力履歴"
        case .map: "地図"
        case .selectionRegistration: "選択文字列を辞書登録"
        }
    }

    var defaultShortcut: MyIMShortcut {
        switch self {
        case .candidateFilter: MyIMShortcut(modifiers: [.option], key: "f")
        case .calendar: MyIMShortcut(modifiers: [.option], key: "c")
        case .time: MyIMShortcut(modifiers: [.option], key: "t")
        case .emoji: MyIMShortcut(modifiers: [.option], key: "e")
        case .bookmarks: MyIMShortcut(modifiers: [.option], key: "b")
        case .dictionaryRegistration: MyIMShortcut(modifiers: [.option], key: "d")
        case .webSearch: MyIMShortcut(modifiers: [.option], key: "w")
        case .externalInformation: MyIMShortcut(modifiers: [.option], key: "o")
        case .selectionBracket: MyIMShortcut(modifiers: [.option], key: "q")
        case .reconversion: MyIMShortcut(modifiers: [.option], key: "r")
        case .inputHistory: MyIMShortcut(modifiers: [.option], key: "h")
        case .map: MyIMShortcut(modifiers: [.option], key: "m")
        case .selectionRegistration:
            MyIMShortcut(serviceKey: SelectionServiceStatus.defaultKeyEquivalent)
        }
    }

    var defaultsKey: String { "FeatureShortcut.\(rawValue)" }

    /// Settings of features that were merged into others
    static let retiredDefaultsKeys = [
        "FeatureShortcut.selectionBracketChoice"
    ]

    /// Also the settings of removed features, such as emoji among the
    /// conversion candidates
    static func removeRetiredSettings() {
        retiredDefaultsKeys.forEach {
            UserDefaults.standard.removeObject(forKey: $0)
        }
        JavaScriptExtensionClient.migrateExternalInformationPanelSetting()
        StandardFeatureSettings().unifyDateTimeFormats()
        InputFeatureSettings().removeRetiredSettings()
    }

    var shortcut: MyIMShortcut {
        if self == .selectionRegistration {
            return SelectionServiceShortcutStore.keyEquivalent
                .map(MyIMShortcut.init(serviceKey:)) ?? defaultShortcut
        }
        guard let value = UserDefaults.standard.string(forKey: defaultsKey),
              let shortcut = MyIMShortcut(storageValue: value) else {
            return defaultShortcut
        }
        return shortcut
    }

    /// Whether the shortcut can be given to this feature: a service takes
    /// only a printable character with Command, Control or Option
    func accepts(_ shortcut: MyIMShortcut) -> Bool {
        self != .selectionRegistration || shortcut.serviceKeyEquivalent != nil
    }

    func save(_ shortcut: MyIMShortcut) {
        if self == .selectionRegistration {
            if let key = shortcut.serviceKeyEquivalent {
                SelectionServiceShortcutStore.save(key)
            }
            return
        }
        UserDefaults.standard.set(shortcut.storageValue, forKey: defaultsKey)
    }

    func reset() {
        if self == .selectionRegistration {
            SelectionServiceShortcutStore.save(SelectionServiceStatus.defaultKeyEquivalent)
            return
        }
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }

    /// Another feature already using the shortcut
    func conflictingFeature(for shortcut: MyIMShortcut) -> MyIMFeatureShortcut? {
        ShortcutConflict.conflictingFeature(
            for: shortcut.storageValue,
            assignedTo: self,
            among: Self.allCases.map { ($0, $0.shortcut.storageValue) }
        )
    }
}

struct MyIMShortcut {
    let modifiers: NSEvent.ModifierFlags
    let key: String

    init(modifiers: NSEvent.ModifierFlags, key: String) {
        self.modifiers = modifiers
        self.key = key.lowercased()
    }

    init?(storageValue: String) {
        // The key "+" is stored after the separator, as in "option++"
        let key: String
        let modifierParts: [String]
        if storageValue == "+" || storageValue.hasSuffix("++") {
            key = "+"
            modifierParts = storageValue.dropLast(2)
                .split(separator: "+").map(String.init)
        } else {
            var parts = storageValue.split(separator: "+").map(String.init)
            guard let last = parts.popLast(), !last.isEmpty else { return nil }
            key = last
            modifierParts = parts
        }
        var modifiers: NSEvent.ModifierFlags = []
        for part in modifierParts {
            switch part {
            case "command": modifiers.insert(.command)
            case "option": modifiers.insert(.option)
            case "control": modifiers.insert(.control)
            case "shift": modifiers.insert(.shift)
            default: return nil
            }
        }
        self.init(modifiers: modifiers, key: key)
    }

    init(serviceKey: ServiceKeyEquivalent) {
        var modifiers: NSEvent.ModifierFlags = []
        if serviceKey.command { modifiers.insert(.command) }
        if serviceKey.control { modifiers.insert(.control) }
        if serviceKey.option { modifiers.insert(.option) }
        if serviceKey.shift { modifiers.insert(.shift) }
        self.init(modifiers: modifiers, key: serviceKey.key)
    }

    /// The key as the Services settings take it, nil for keys they do not
    /// take, such as Return or the arrows
    var serviceKeyEquivalent: ServiceKeyEquivalent? {
        ServiceKeyEquivalent(
            command: modifiers.contains(.command),
            control: modifiers.contains(.control),
            option: modifiers.contains(.option),
            shift: modifiers.contains(.shift),
            key: key
        )
    }

    init?(event: NSEvent) {
        let modifiers = event.shortcutModifiers
        guard !modifiers.intersection([.command, .option, .control]).isEmpty,
              let key = Self.keyName(for: event) else {
            return nil
        }
        self.init(modifiers: modifiers, key: key)
    }

    var storageValue: String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("control") }
        if modifiers.contains(.option) { parts.append("option") }
        if modifiers.contains(.shift) { parts.append("shift") }
        if modifiers.contains(.command) { parts.append("command") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    var displayName: String {
        var value = ""
        if modifiers.contains(.control) { value += "⌃" }
        if modifiers.contains(.option) { value += "⌥" }
        if modifiers.contains(.shift) { value += "⇧" }
        if modifiers.contains(.command) { value += "⌘" }
        let keyLabels = [
            "return": "↩", "tab": "Tab", "space": "Space",
            "delete": "⌫", "escape": "Esc", "left": "←",
            "right": "→", "down": "↓", "up": "↑"
        ]
        value += keyLabels[key] ?? key.uppercased()
        return value
    }

    func matches(_ event: NSEvent) -> Bool {
        let eventModifiers = event.shortcutModifiers
        guard eventModifiers == modifiers else { return false }
        return Self.keyName(for: event) == key
    }

    private static let specialKeys: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 49: "space",
        51: "delete", 53: "escape", 123: "left", 124: "right",
        125: "down", 126: "up", 122: "f1", 120: "f2",
        99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7",
        100: "f8", 101: "f9", 109: "f10", 103: "f11", 111: "f12"
    ]
    private static let ansiKeys: [UInt16: String] = [
        0: "a", 1: "s", 2: "d", 3: "f", 4: "h", 5: "g",
        6: "z", 7: "x", 8: "c", 9: "v", 11: "b", 12: "q",
        13: "w", 14: "e", 15: "r", 16: "y", 17: "t", 18: "1",
        19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9",
        26: "7", 28: "8", 29: "0", 31: "o", 32: "u", 34: "i",
        35: "p", 37: "l", 38: "j", 40: "k", 45: "n", 46: "m"
    ]

    /// The keys of this name on the keyboard, empty for one told only by
    /// its character
    var keyCodes: [UInt16] {
        (Self.specialKeys.filter { $0.value == key }.map(\.key)
            + Self.ansiKeys.filter { $0.value == key }.map(\.key)).sorted()
    }

    private static func keyName(for event: NSEvent) -> String? {
        if let special = specialKeys[event.keyCode] { return special }
        if let ansiKey = ansiKeys[event.keyCode] { return ansiKey }
        guard let characters = event.charactersIgnoringModifiers?.lowercased(),
              characters.count == 1 else {
            return nil
        }
        return characters
    }
}

extension MyIMFeatureShortcut {
    /// The emoji shortcut; unchanged, Option and the E key on any layout
    static func matchesEmoji(_ event: NSEvent) -> Bool {
        if UserDefaults.standard.object(forKey: emoji.defaultsKey) == nil {
            let modifiers = event.shortcutModifiers
            return event.keyCode == 14 && modifiers == [.option]
        }
        return emoji.shortcut.matches(event)
    }
}

extension NSEvent {
    /// The modifiers a shortcut is defined with, without Caps Lock and the
    /// keypad flag
    var shortcutModifiers: NSEvent.ModifierFlags {
        modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad])
    }
}

/// The key of myim's selection service in the Services settings. A change
/// there takes effect at once, also in applications already running, and
/// is kept by the system; `pbs -flush` is never used, as it stops the
/// services until pbs starts again
enum SelectionServiceShortcutStore {
    private static let domain = "pbs" as CFString
    private static let statusKey = "NSServicesStatus" as CFString

    private static var status: [String: Any] {
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue(statusKey, domain) as? [String: Any]) ?? [:]
    }

    static var keyEquivalent: ServiceKeyEquivalent? {
        SelectionServiceStatus.keyEquivalent(in: status)
    }

    static func save(_ key: ServiceKeyEquivalent) {
        let updated = SelectionServiceStatus.updating(status, keyEquivalent: key)
        CFPreferencesSetAppValue(statusKey, updated as CFDictionary, domain)
        CFPreferencesAppSynchronize(domain)
    }

    private static let initializedKey = "SelectionServiceShortcutInitialized"

    /// The service gets ⌃⌥D once, where no key is set; a key removed later
    /// in System Settings stays removed
    static func setDefaultOnce() {
        guard !UserDefaults.standard.bool(forKey: initializedKey) else { return }
        UserDefaults.standard.set(true, forKey: initializedKey)
        if keyEquivalent == nil {
            save(SelectionServiceStatus.defaultKeyEquivalent)
        }
    }
}
