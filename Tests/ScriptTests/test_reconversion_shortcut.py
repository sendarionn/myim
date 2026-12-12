import unittest
from pathlib import Path


SOURCES = Path(__file__).parents[2] / "Sources" / "MyIMEMacOS"


class ReconversionShortcutTests(unittest.TestCase):
    """Reconversion starts with its own shortcut, never with Tab, which
    applications also use to move focus"""

    def setUp(self):
        self.controller = (SOURCES / "InputController.swift").read_text(
            encoding="utf-8"
        )

    def body(self, signature):
        start = self.controller.index(signature)
        return self.controller[start:self.controller.index("\n    }\n", start)]

    def test_tab_does_not_reconvert(self):
        self.assertNotIn("beginReconversionIfPossible",
                         self.body("private func handleTab("))

    def test_option_r_reconverts_and_is_taken(self):
        shortcuts = (SOURCES / "MyIMFeatureShortcut.swift").read_text(
            encoding="utf-8"
        )
        self.assertIn(
            'case .reconversion: MyIMShortcut(modifiers: [.option], key: "r")',
            shortcuts,
        )
        start = self.controller.index(
            "if MyIMFeatureShortcut.reconversion.shortcut.matches(event) {"
        )
        branch = self.controller[start:start + 300]
        self.assertIn("beginReconversionIfPossible(client: sender)", branch)
        self.assertIn("return true", branch)

    def test_reconversion_commits_offer_no_next_input(self):
        commit = self.body("    private func commit(\n")
        captured = commit.index("let isReconversion = reconversionOriginal != nil")
        self.assertLess(captured, commit.index("reconversionOriginal = nil"))
        branch = commit[commit.index("if isReconversion {"):]
        self.assertLess(branch.index("dismissNextInputCandidates"),
                        branch.index("recordCommittedInput("))
        self.assertIn("} else if", branch[:branch.index("recordCommittedInput(")])
        begin = self.body("private func beginReconversionIfPossible(")
        self.assertLess(begin.index("dismissNextInputCandidates"),
                        begin.index("reconversionOriginal = candidate"))


class ReconversionReadingChoiceTests(unittest.TestCase):
    """Several typed inputs for the reconverted text are offered before
    converting; choosing one neither commits nor learns, and every way the
    reconversion ends also ends the choice"""

    def setUp(self):
        self.controller = (SOURCES / "InputController.swift").read_text(
            encoding="utf-8"
        )

    def body(self, signature):
        start = self.controller.index(signature)
        return self.controller[start:self.controller.index("\n    }\n", start)]

    def test_the_first_input_is_not_taken_without_a_choice(self):
        begin = self.body("private func beginReconversionIfPossible(")
        self.assertNotIn("readings.first", begin)
        self.assertIn("ReconversionReadingChoice.start(", begin)
        self.assertIn("case let .choose(choice):", begin)

    def test_the_choice_takes_the_keys_first(self):
        handler = self.controller.index(
            "if reconversionReadingChoice != nil {\n"
            "            return handleReconversionReadingKey("
        )
        self.assertLess(handler, self.controller.index(
            "if isEmojiShortcut(event) {"
        ))
        self.assertLess(handler, self.controller.index(
            "if MyIMFeatureShortcut.reconversion.shortcut.matches(event) {"
        ))

    def test_choosing_neither_commits_nor_learns(self):
        for signature in [
            "private func handleReconversionReadingKey(",
            "private func applyReconversionReadingChoice(",
            "private func beginReconversionReadingChoice(",
        ]:
            body = self.body(signature)
            self.assertNotIn("commit(", body.replace(
                "restoreReconversionOriginal(", ""
            ), signature)
            self.assertNotIn("record", body, signature)
        key = self.body("private func handleReconversionReadingKey(")
        self.assertIn("restoreReconversionOriginal(client: sender)", key)

    def test_every_end_of_the_reconversion_ends_the_choice(self):
        commit = self.body("    private func commit(\n")
        self.assertIn("finishReconversionReadingChoice()", commit)
        self.assertIn(
            "finishReconversionReadingChoice()",
            self.body("private func resetTransientInteractionState("),
        )
        session = self.body("private func finishControllerSession(")
        self.assertIn("hasMarkedComposition", session)


if __name__ == "__main__":
    unittest.main()
