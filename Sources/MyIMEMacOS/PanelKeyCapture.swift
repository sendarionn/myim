@preconcurrency import Carbon
import Foundation
import os

/// A key that operates a panel the input method shows near the caret
enum PanelKeyCommand: Equatable {
    case previous
    case next
    /// The left and right arrows of panels that tell them from up and down;
    /// the others take them as `previous` and `next`
    case left
    case right
    /// Tab and Shift+Tab, told apart from the arrows for panels where Tab
    /// also starts a conversion
    case tab
    case backTab
    case apply
    case cancel
    case deleteBackward
}

/// Takes the keys that operate a panel as hot keys while it is shown, so
/// applications such as Chrome and VS Code, which also act on keys the input
/// method handled when there is no marked text, do not move their cursor,
/// focus or text with them; nothing is registered while the panel is closed.
/// A hot key reaches only its handler, so each press is handled once
final class PanelKeyCapture {
    private typealias Key = (keyCode: Int, modifiers: Int, command: PanelKeyCommand)

    private static let navigationKeys: [Key] = [
        (kVK_LeftArrow, 0, .previous),
        (kVK_UpArrow, 0, .previous),
        (kVK_RightArrow, 0, .next),
        (kVK_DownArrow, 0, .next),
        (kVK_Tab, 0, .tab),
        (kVK_Tab, shiftKey, .backTab),
        (kVK_Return, 0, .apply),
        (kVK_ANSI_KeypadEnter, 0, .apply),
        (kVK_Escape, 0, .cancel)
    ]

    /// The same keys with left and right told apart from up and down
    private static func directional(_ keys: [Key]) -> [Key] {
        keys.map { key in
            switch key.keyCode {
            case kVK_LeftArrow: (key.keyCode, key.modifiers, .left)
            case kVK_RightArrow: (key.keyCode, key.modifiers, .right)
            default: key
            }
        }
    }

    /// Key codes of every captured key, for events that still arrive
    static let capturedKeyCodes: Set<UInt16> = Set(
        (navigationKeys.map(\.keyCode) + [kVK_Delete]).map { UInt16($0) }
    )

    static let selectionBracket = PanelKeyCapture(
        category: "selection-bracket",
        signature: 0x4D_59_42_4B,
        keys: navigationKeys,
        handler: { InputController.handleSelectionBracketCommand($0) }
    )

    /// The candidates of a selection reconverted through the clipboard,
    /// with no marked text in the document; Space moves through them as in
    /// any conversion
    static let clipboardReconversion = PanelKeyCapture(
        category: "clipboard-reconversion",
        signature: 0x4D_59_52_43,
        keys: navigationKeys + [
            (kVK_Space, 0, .next),
            (kVK_Space, shiftKey, .previous)
        ],
        handler: { InputController.handleClipboardReconversionCommand($0) }
    )

    static let inputHistory = PanelKeyCapture(
        category: "input-history",
        signature: 0x4D_59_49_48,
        keys: navigationKeys,
        handler: { InputController.handleInputHistoryCommand($0) }
    )

    /// Backspace edits the search text, and must not delete the document's
    /// text; left and right go across the two lists
    static let bookmark = PanelKeyCapture(
        category: "bookmark",
        signature: 0x4D_59_42_4D,
        keys: directional(navigationKeys + [(kVK_Delete, 0, .deleteBackward)]),
        handler: { InputController.handleBookmarkPanelCommand($0) }
    )

    /// The map panel takes the same keys; Backspace edits its search text
    static let map = PanelKeyCapture(
        category: "map",
        signature: 0x4D_59_4D_50,
        keys: navigationKeys + [(kVK_Delete, 0, .deleteBackward)],
        handler: { InputController.handleMapPanelCommand($0) }
    )

    private let logger: Logger
    private let signature: OSType
    private let keys: [Key]
    private let handler: (PanelKeyCommand) -> Void
    private var hotKeys: [EventHotKeyRef] = []

    var isCapturing: Bool { !hotKeys.isEmpty }

    private init(
        category: String,
        signature: OSType,
        keys: [Key],
        handler: @escaping (PanelKeyCommand) -> Void
    ) {
        logger = Logger(
            subsystem: "io.github.sendarionn.inputmethod.myime",
            category: category
        )
        self.signature = signature
        self.keys = keys
        self.handler = handler
        CarbonHotKeys.route(signature: signature) { [weak self] id, isPressed in
            guard let self, let command = self.command(for: id) else {
                return false
            }
            if isPressed {
                DispatchQueue.main.async {
                    self.handler(command)
                }
            }
            return true
        }
    }

    private func command(for identifier: UInt32) -> PanelKeyCommand? {
        let index = Int(identifier) - 1
        return keys.indices.contains(index) ? keys[index].command : nil
    }

    /// Returns false, with nothing left registered, unless every key is
    /// taken, so a key the panel shows as working never reaches the
    /// application
    func begin() -> Bool {
        end()
        for (index, key) in keys.enumerated() {
            let id = UInt32(index + 1)
            switch CarbonHotKeys.register(
                keyCode: UInt32(key.keyCode),
                modifiers: UInt32(key.modifiers),
                signature: signature,
                id: id
            ) {
            case let .success(reference):
                hotKeys.append(reference)
            case let .failure(error):
                logger.error(
                    "hot key registration failed id=\(id, privacy: .public) status=\(error.status, privacy: .public)"
                )
                end()
                return false
            }
        }
        return true
    }

    func end() {
        CarbonHotKeys.unregister(hotKeys)
        hotKeys = []
    }
}
