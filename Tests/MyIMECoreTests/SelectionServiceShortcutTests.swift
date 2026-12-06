import Foundation
import Testing
@testable import MyIMECore

@Suite
struct SelectionServiceShortcutTests {
    @Test
    func readsAndWritesTheServicesSettingsForm() {
        let key = ServiceKeyEquivalent(string: "~^d")
        #expect(key?.control == true && key?.option == true && key?.command == false)
        #expect(key?.key == "d")
        #expect(key?.string == "~^d")
        // Modifiers in any order; Shift as $
        #expect(ServiceKeyEquivalent(string: "^~$k")?.string == "~^$k")
        #expect(ServiceKeyEquivalent(string: "@k")?.command == true)
    }

    /// The Services settings take one printable character with Command,
    /// Control or Option
    @Test
    func refusesKeysTheServicesSettingsDoNotTake() {
        for key in ["return", "left", "f1", "", "ab", " ", "あ"] {
            #expect(ServiceKeyEquivalent(command: false, control: true, option: true,
                                         shift: false, key: key) == nil, "\(key)")
        }
        #expect(ServiceKeyEquivalent(command: false, control: false, option: false,
                                     shift: true, key: "d") == nil)
        #expect(ServiceKeyEquivalent(string: "d") == nil)
        #expect(ServiceKeyEquivalent(string: "x^d") == nil)
        #expect(ServiceKeyEquivalent(command: false, control: true, option: false,
                                     shift: false, key: "1")?.string == "^1")
    }

    @Test
    func updatingKeepsOtherServicesAndTheEntrysOtherSettings() {
        let other = "com.example.app - Other - run"
        let status: [String: Any] = [
            other: ["key_equivalent": "@$o", "enabled_context_menu": false],
            SelectionServiceStatus.entryKey: ["enabled_services_menu": true, "key_equivalent": "~^d"]
        ]
        let updated = SelectionServiceStatus.updating(
            status, keyEquivalent: ServiceKeyEquivalent(string: "~^j")!
        )
        #expect(SelectionServiceStatus.keyEquivalent(in: updated)?.string == "~^j")
        let entry = updated[SelectionServiceStatus.entryKey] as? [String: Any]
        #expect(entry?["enabled_services_menu"] as? Bool == true)
        let kept = updated[other] as? [String: Any]
        #expect(kept?["key_equivalent"] as? String == "@$o")
        #expect(kept?["enabled_context_menu"] as? Bool == false)
        // An entry not there yet is made with the key alone
        let made = SelectionServiceStatus.updating([:], keyEquivalent: SelectionServiceStatus.defaultKeyEquivalent)
        #expect(SelectionServiceStatus.keyEquivalent(in: made)?.string == "~^d")
    }

    /// The entry is named from the service the bundle declares
    @Test
    func theEntryNameFollowsTheServiceDefinition() throws {
        let plist = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("macOS/SelectionService-Info.plist")
        let info = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                as? [String: Any]
        )
        let service = try #require((info["NSServices"] as? [[String: Any]])?.first)
        let menuItem = (service["NSMenuItem"] as? [String: String])?["default"]
        #expect(SelectionServiceStatus.entryKey
            == "\(info["CFBundleIdentifier"] as? String ?? "") - \(menuItem ?? "") - \(service["NSMessage"] as? String ?? "")")
    }
}
