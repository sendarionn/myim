@preconcurrency import AppKit
@preconcurrency import Carbon
import os

/// Takes the keys of the time input as hot keys while it is open, so the
/// application keeps the focus without acting on them. Unlike
/// `PanelKeyCapture`, each key is handed on as the key event it was, since
/// Shift extends a range and Option sets the step, and held arrows repeat
final class TimeKeyCapture {
    static let shared = TimeKeyCapture()

    private typealias Key = (keyCode: Int, modifiers: Int)

    private static let signature: OSType = 0x4D_59_54_4D
    private static let logger = Logger(
        subsystem: "io.github.sendarionn.inputmethod.myime",
        category: "time"
    )

    private static let repeatingKeys: [Key] = keys(
        [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow],
        modifiers: [0, shiftKey, optionKey, shiftKey | optionKey]
    ) + keys([kVK_Tab], modifiers: [0, shiftKey])

    /// Those after Delete do nothing here, but would move or delete in an
    /// application that acts on keys the input method handled
    private static let singleKeys: [Key] = keys(
        [
            kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape, kVK_Delete,
            kVK_ForwardDelete, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
            kVK_Space
        ],
        modifiers: [0, shiftKey]
    )

    private static let allKeys = repeatingKeys + singleKeys

    private static func keys(_ keyCodes: [Int], modifiers: [Int]) -> [Key] {
        keyCodes.flatMap { keyCode in
            modifiers.map { (keyCode: keyCode, modifiers: $0) }
        }
    }

    private var hotKeys: [EventHotKeyRef] = []
    private var repeatingID: UInt32?
    private var repeatTimer: DispatchSourceTimer?

    var isCapturing: Bool { !hotKeys.isEmpty }

    private init() {
        CarbonHotKeys.route(signature: Self.signature) { id, isPressed in
            DispatchQueue.main.async {
                if isPressed {
                    TimeKeyCapture.shared.press(id)
                } else {
                    TimeKeyCapture.shared.stopRepeating(id)
                }
            }
            return true
        }
    }

    /// Returns false, with nothing left registered, unless every key is taken
    func begin() -> Bool {
        end()
        for (index, key) in Self.allKeys.enumerated() {
            let id = UInt32(index + 1)
            switch CarbonHotKeys.register(
                keyCode: UInt32(key.keyCode),
                modifiers: UInt32(key.modifiers),
                signature: Self.signature,
                id: id
            ) {
            case let .success(reference):
                hotKeys.append(reference)
            case let .failure(error):
                Self.logger.error(
                    "hot key registration failed id=\(id, privacy: .public) status=\(error.status, privacy: .public)"
                )
                end()
                return false
            }
        }
        return true
    }

    func end() {
        stopRepeating()
        CarbonHotKeys.unregister(hotKeys)
        hotKeys = []
    }

    private func press(_ id: UInt32) {
        stopRepeating()
        send(id, isRepeat: false)
        guard isCapturing, Int(id) <= Self.repeatingKeys.count else { return }
        repeatingID = id
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(
            deadline: .now() + NSEvent.keyRepeatDelay,
            repeating: NSEvent.keyRepeatInterval,
            leeway: .milliseconds(5)
        )
        timer.setEventHandler { [weak self] in
            guard let self, self.repeatingID == id else { return }
            self.send(id, isRepeat: true)
        }
        repeatTimer = timer
        timer.resume()
    }

    private func stopRepeating(_ id: UInt32? = nil) {
        if let id, id != repeatingID { return }
        repeatTimer?.cancel()
        repeatTimer = nil
        repeatingID = nil
    }

    private func send(_ id: UInt32, isRepeat: Bool) {
        let index = Int(id) - 1
        // A press still queued when the time input closed is dropped
        guard isCapturing, Self.allKeys.indices.contains(index) else { return }
        let key = Self.allKeys[index]
        var modifiers: NSEvent.ModifierFlags = []
        if key.modifiers & shiftKey != 0 { modifiers.insert(.shift) }
        if key.modifiers & optionKey != 0 { modifiers.insert(.option) }
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: isRepeat,
            keyCode: UInt16(key.keyCode)
        ) else { return }
        InputController.handleTimeKey(event)
    }
}
