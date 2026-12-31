import json
import subprocess
import unittest
from pathlib import Path


SCRIPT = (
    Path(__file__).parents[2]
    / "Sources"
    / "MyIMEMacOS"
    / "Resources"
    / "Extensions"
    / "time.js"
)


class TimeExtensionTests(unittest.TestCase):
    def time_candidate_entries(self, hour, minute):
        runner = f"""
const fs = require("fs")
eval(fs.readFileSync({json.dumps(str(SCRIPT))}, "utf8"))
process.stdout.write(JSON.stringify(candidates({{
  input: "time",
  parameters: {{ hour: {json.dumps(str(hour))}, minute: {json.dumps(str(minute))} }}
}})))
"""
        completed = subprocess.run(
            ["node", "-e", runner],
            check=True,
            capture_output=True,
            text=True,
        )
        return json.loads(completed.stdout)

    def candidates(self, hour, minute):
        return [entry["value"] for entry in self.time_candidate_entries(hour, minute)]

    def range_entries(self, start, end):
        runner = f"""
const fs = require("fs")
eval(fs.readFileSync({json.dumps(str(SCRIPT))}, "utf8"))
process.stdout.write(JSON.stringify(timeRangeFormats({{
  input: "time",
  parameters: {{ start: {json.dumps(str(start))}, end: {json.dumps(str(end))} }}
}})))
"""
        completed = subprocess.run(
            ["node", "-e", runner],
            check=True,
            capture_output=True,
            text=True,
        )
        return json.loads(completed.stdout)

    def range_text(self, start, end):
        return [entry["value"] for entry in self.range_entries(start, end)]

    def test_range_on_the_hour_also_comes_as_hours_only(self):
        self.assertEqual(self.range_text(13 * 60, 14 * 60), [
            "13〜14時", "13 - 14時", "13から14時",
            "13時0分〜14時0分", "13:00〜14:00",
            "13時0分 - 14時0分", "13:00 - 14:00",
            "13時0分から14時0分", "13:00から14:00",
        ])

    def test_both_ends_take_the_same_format_of_the_clock(self):
        self.assertEqual(self.range_text(9 * 60 + 5, 10 * 60 + 15), [
            "9時5分〜10時15分", "09:05〜10:15",
            "9時5分 - 10時15分", "09:05 - 10:15",
            "9時5分から10時15分", "09:05から10:15",
        ])

    def test_half_is_offered_at_each_end_that_has_it(self):
        both = self.range_text(13 * 60 + 30, 14 * 60 + 30)
        start_only = self.range_text(13 * 60 + 30, 14 * 60 + 45)
        end_only = self.range_text(13 * 60 + 15, 14 * 60 + 30)

        self.assertIn("13時半〜14時半", both)
        self.assertEqual(len(both), 5)
        self.assertEqual(
            [text for text in start_only if "半" in text],
            ["13時半〜14時45分"],
        )
        self.assertEqual(
            [text for text in end_only if "半" in text],
            ["13時15分〜14時半"],
        )

    def test_clock_formats_are_unchanged(self):
        self.assertEqual(self.candidates(9, 30), ["9時30分", "09:30", "9時半"])

    def test_time_ui_candidates_have_stable_format_ids(self):
        self.assertEqual(self.time_candidate_entries(9, 30), [
            {"value": "9時30分", "preferenceID": "time_ui:single:kanji"},
            {"value": "09:30", "preferenceID": "time_ui:single:numeric"},
            {"value": "9時半", "preferenceID": "time_ui:single:half"},
        ])

    def test_range_candidates_identify_format_and_separator(self):
        self.assertEqual(self.range_entries(13 * 60, 14 * 60)[:4], [
            {"value": "13〜14時", "preferenceID": "time_ui:range:hour:wave"},
            {"value": "13 - 14時", "preferenceID": "time_ui:range:hour:hyphen"},
            {"value": "13から14時", "preferenceID": "time_ui:range:hour:kara"},
            {
                "value": "13時0分〜14時0分",
                "preferenceID": "time_ui:range:kanji:wave",
            },
        ])

    def test_range_that_does_not_end_after_it_starts_gives_nothing(self):
        self.assertEqual(self.range_text(14 * 60, 13 * 60), [])
        self.assertEqual(self.range_text(60, 60), [])
        self.assertEqual(self.range_text(0, 24 * 60 + 1), [])

    def direct_candidates(self, value):
        runner = f"""
const fs = require("fs")
eval(fs.readFileSync({json.dumps(str(SCRIPT))}, "utf8"))
process.stdout.write(JSON.stringify(candidates({{
  input: {json.dumps(value)},
  parameters: {{}}
}})))
"""
        completed = subprocess.run(
            ["node", "-e", runner],
            check=True,
            capture_output=True,
            text=True,
        )
        return json.loads(completed.stdout)

    def test_formats_selected_time_in_definition_order(self):
        self.assertEqual(
            self.candidates(14, 5),
            ["14時5分", "14:05"],
        )

    def test_preserves_midnight_and_one_minute_precision(self):
        self.assertEqual(
            self.candidates(0, 7),
            ["0時7分", "00:07"],
        )

    def test_adds_half_hour_only_for_thirty_minutes(self):
        self.assertEqual(
            self.candidates(14, 30),
            ["14時30分", "14:30", "14時半"],
        )
        self.assertEqual(
            self.candidates(9, 30),
            ["9時30分", "09:30", "9時半"],
        )
        self.assertNotIn("14時半", self.candidates(14, 25))

    def test_rejects_invalid_values(self):
        self.assertEqual(self.candidates(24, 0), [])
        self.assertEqual(self.candidates(10, 60), [])

    def test_formats_direct_time_without_repeating_the_input(self):
        expected = {
            "00:00": ["0時0分"],
            "00:30": ["0時30分", "0時半"],
            "09:05": ["9時5分"],
            "09:30": ["9時30分", "9時半"],
            "14:30": ["14時30分", "14時半"],
            "23:59": ["23時59分"],
        }
        for value, candidates in expected.items():
            with self.subTest(value=value):
                self.assertEqual(self.direct_candidates(value), candidates)
                self.assertNotIn(value, candidates)

    def test_direct_time_candidates_remain_plain_strings(self):
        self.assertTrue(all(
            isinstance(candidate, str)
            for candidate in self.direct_candidates("09:30")
        ))

    def test_formats_direct_time_typed_without_the_colon(self):
        expected = {
            "0000": ["0時0分", "00:00"],
            "0930": ["9時30分", "09:30", "9時半"],
            "1100": ["11時0分", "11:00"],
            "1300": ["13時0分", "13:00"],
            "2359": ["23時59分", "23:59"],
        }
        for value, candidates in expected.items():
            with self.subTest(value=value):
                self.assertEqual(self.direct_candidates(value), candidates)

    def test_rejects_invalid_or_partial_direct_time(self):
        for value in [
            "24:00", "12:60", "99:99", "9:30", "14:3",
            "14:", "abc14:30", "14:30abc",
            "2400", "1260", "930", "13000", "14::30", "1430abc",
        ]:
            with self.subTest(value=value):
                self.assertEqual(self.direct_candidates(value), [])

    def test_declares_only_relevant_direct_input_prefixes(self):
        source = SCRIPT.read_text()

        self.assertIn("// @myim-prefix time", source)
        self.assertIn("// @myim-prefix 0", source)
        self.assertIn("// @myim-prefix 1", source)
        self.assertIn("// @myim-prefix 2", source)


if __name__ == "__main__":
    unittest.main()
