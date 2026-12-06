import re
import unittest
from pathlib import Path


SOURCE = (Path(__file__).parents[2] / "Sources" / "MyIMSelectionService"
          / "SelectionRegistrationWindowController.swift")


class SelectionRegistrationWindowTests(unittest.TestCase):
    """The inserted text view was created without a frame and stayed 0
    wide in its scroll view, laying out none of the text"""

    def setUp(self):
        source = SOURCE.read_text(encoding="utf-8")
        start = source.index("private func makeWindow()")
        self.window = source[start:source.index("let insertedScrollView", start)]

    def test_the_inserted_text_view_follows_the_scroll_views_width(self):
        self.assertIn("insertedTextView.autoresizingMask = [.width]", self.window)
        self.assertIn("insertedTextView.textContainer?.widthTracksTextView = true", self.window)
        self.assertIn("insertedTextView.isHorizontallyResizable = false", self.window)

    def test_long_text_grows_downward_to_be_scrolled(self):
        self.assertIn("insertedTextView.isVerticallyResizable = true", self.window)
        self.assertRegex(self.window, re.compile(r"insertedTextView\.maxSize = NSSize\(\s*width: CGFloat\.greatestFiniteMagnitude,\s*height: CGFloat\.greatestFiniteMagnitude", re.S))


if __name__ == "__main__":
    unittest.main()
