import unittest
from pathlib import Path

ROOT = Path(__file__).parents[2]
SOURCES = ROOT / "Sources" / "MyIMEMacOS"


class DefaultExtensionUpdatePromptTests(unittest.TestCase):
    """The update dialog opens by itself once per launch, not per input"""

    def test_it_is_checked_at_launch_and_nowhere_else(self):
        main = (SOURCES / "main.swift").read_text()
        start = "DefaultExtensionUpdatePrompter.shared.start()"
        self.assertEqual(main.count(start), 1)
        # After the server is up, not in the command-line branch
        self.assertGreater(main.index(start), main.index("IMKServer("))
        callers = [path.name for path in SOURCES.glob("*.swift")
                   if "offerDefaultExtensionUpdates()" in path.read_text()]
        self.assertEqual(sorted(callers), ["DefaultExtensionUpdatePrompter.swift", "InputController.swift"])
        controller = (SOURCES / "InputController.swift").read_text()
        self.assertEqual(controller.count("offerDefaultExtensionUpdates()"), 1)
        for handler in ("override func activateServer(", "override func handle("):
            body = controller[controller.index(handler):]
            body = body[:body.index("\n    }\n")]
            self.assertNotIn("Prompter", body)

    def test_one_list_and_one_dialog_for_every_session(self):
        controller = (SOURCES / "InputController.swift").read_text()
        self.assertIn("private static let javaScriptExtensionSettingsController", controller)
        self.assertNotIn("lazy var javaScriptExtensionSettingsController", controller)

    def test_later_records_nothing_and_each_file_is_chosen(self):
        settings = (SOURCES / "JavaScriptExtensionSettingsController.swift").read_text()
        sheet = settings[settings.index("alert.beginSheetModal(for: panel)"):]
        later = sheet.index("guard response == .alertFirstButtonReturn else {")
        self.assertLess(later, sheet.index("applyExtensionUpdateChoices("))
        self.assertIn("NSButton(checkboxWithTitle: fileName", settings)
        # Opening by itself, it is not applied by a Return meant elsewhere
        self.assertIn('alert.addButton(withTitle: "適用").keyEquivalent = ""', settings)
        self.assertIn("panel.orderFrontRegardless()", settings)
        self.assertIn("[.moveToActiveSpace, .fullScreenAuxiliary]", settings)

    def test_the_installation_tells_of_pending_updates_without_stopping(self):
        main = (SOURCES / "main.swift").read_text()
        command = main[main.index('case "--install-default-extensions":'):main.index('case "--verify-panel-runtime":')]
        self.assertIn("DEFAULT_EXTENSION_UPDATES_PENDING=", command)
        self.assertNotIn("throw", command[command.index("defaultExtensionConflicts()"):])


if __name__ == "__main__":
    unittest.main()
