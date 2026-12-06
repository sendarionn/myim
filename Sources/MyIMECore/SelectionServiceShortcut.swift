import Foundation

/// The key of a macOS Services entry as the Services settings keep it:
/// `@` Command, `^` Control, `~` Option and `$` Shift before one printable
/// character in lower case, as `~^d` for ⌃⌥D. Shift is written as `$`; an
/// upper case letter for it was found not to work
public struct ServiceKeyEquivalent: Equatable, Sendable {
    public let command: Bool
    public let control: Bool
    public let option: Bool
    public let shift: Bool
    public let key: String

    public init?(command: Bool, control: Bool, option: Bool, shift: Bool, key: String) {
        guard Self.isUsableKey(key), command || control || option else { return nil }
        self.command = command
        self.control = control
        self.option = option
        self.shift = shift
        self.key = key.lowercased()
    }

    /// The Services settings' value, modifiers in any order
    public init?(string: String) {
        guard let last = string.last else { return nil }
        var command = false, control = false, option = false, shift = false
        for modifier in string.dropLast() {
            switch modifier {
            case "@": command = true
            case "^": control = true
            case "~": option = true
            case "$": shift = true
            default: return nil
            }
        }
        self.init(command: command, control: control, option: option, shift: shift,
                  key: String(last))
    }

    public var string: String {
        (command ? "@" : "") + (option ? "~" : "") + (control ? "^" : "")
            + (shift ? "$" : "") + key
    }

    /// One printable ASCII character other than the modifiers' marks; the
    /// Services settings take no special keys such as Return or arrows
    public static func isUsableKey(_ key: String) -> Bool {
        guard key.count == 1, let scalar = key.unicodeScalars.first,
              scalar.isASCII, (0x21...0x7E).contains(scalar.value) else { return false }
        return !"@^~$".contains(key)
    }
}

/// myim's selection service in the Services settings (the `pbs` domain's
/// `NSServicesStatus`), which hold each service's key by an entry named
/// from its bundle, menu item and message
public enum SelectionServiceStatus {
    public static let bundleIdentifier = "io.github.sendarionn.myim.selection-service"
    public static let menuItem = "myimで選択文字列を取得"
    public static let message = "captureSelection"
    public static let entryKey = "\(bundleIdentifier) - \(menuItem) - \(message)"

    /// ⌃⌥D, which the service had before its key could be set in myim
    public static let defaultKeyEquivalent = ServiceKeyEquivalent(string: "~^d")!

    public static func keyEquivalent(in status: [String: Any]) -> ServiceKeyEquivalent? {
        ((status[entryKey] as? [String: Any])?["key_equivalent"] as? String)
            .flatMap(ServiceKeyEquivalent.init(string:))
    }

    /// The status with myim's key set; other services, and the entry's own
    /// other settings, are kept as they are
    public static func updating(
        _ status: [String: Any],
        keyEquivalent: ServiceKeyEquivalent
    ) -> [String: Any] {
        var status = status
        var entry = (status[entryKey] as? [String: Any]) ?? [:]
        entry["key_equivalent"] = keyEquivalent.string
        status[entryKey] = entry
        return status
    }
}
