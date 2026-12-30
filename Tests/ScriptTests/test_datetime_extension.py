import json
import os
import subprocess
import unittest
from pathlib import Path


EXTENSIONS = (
    Path(__file__).parents[2]
    / "Sources"
    / "MyIMEMacOS"
    / "Resources"
    / "Extensions"
)
REPOSITORY = Path(__file__).parents[2]


class DateTimeExtensionTests(unittest.TestCase):
    def candidates(
        self,
        value,
        timestamp="2026-09-20T00:00:00+09:00",
        timezone="Asia/Tokyo",
    ):
        script = EXTENSIONS / "datetime.js"
        runner = f"""
const fs = require("fs")
eval(fs.readFileSync({json.dumps(str(script))}, "utf8"))
process.stdout.write(JSON.stringify(candidates({{
  input: {json.dumps(value)},
  timestamp: {json.dumps(timestamp)},
  settings: {{ dateTimeCandidatesEnabled: ["true"] }}
}})))
"""
        environment = os.environ.copy()
        environment["TZ"] = timezone
        completed = subprocess.run(
            ["node", "-e", runner],
            check=True,
            capture_output=True,
            text=True,
            env=environment,
        )
        return json.loads(completed.stdout)

    def values(self, value):
        return [
            candidate["value"] if isinstance(candidate, dict) else candidate
            for candidate in self.candidates(value)
        ]

    def test_suggests_parenthesized_weekdays_for_multiple_readings(self):
        readings = {
            "nichi": "(日)", "nichiyou": "(日)", "nichiyoubi": "(日)",
            "getsu": "(月)", "getsuyou": "(月)", "getsuyoubi": "(月)",
            "ka": "(火)", "kayou": "(火)", "kayoubi": "(火)",
            "sui": "(水)", "suiyou": "(水)", "suiyoubi": "(水)",
            "moku": "(木)", "mokuyou": "(木)", "mokuyoubi": "(木)",
            "kin": "(金)", "kinyou": "(金)", "kinyoubi": "(金)",
            "do": "(土)", "doyou": "(土)", "doyoubi": "(土)",
        }
        for reading, expected in readings.items():
            with self.subTest(reading=reading):
                self.assertEqual(self.values(reading), [expected])

    def test_parses_past_month_and_day_using_the_next_year(self):
        self.assertEqual(self.values("9/1"), ["20270901", "9/1(水)"])
        self.assertEqual(self.values("0906"), ["20270906", "9/6(月)"])

    def test_parses_eight_digit_date_with_an_explicit_year(self):
        self.assertEqual(self.values("20260906"), ["9/6(日)"])

    def test_rejects_nonexistent_dates(self):
        self.assertEqual(self.values("2/30"), [])
        self.assertEqual(self.values("20260229"), [])

    def test_marks_relative_dates_and_current_times_as_dynamic(self):
        for reading in ("kyou", "ashita", "kinou", "ima"):
            with self.subTest(reading=reading):
                candidates = self.candidates(reading)
                self.assertTrue(candidates)
                self.assertTrue(all(
                    candidate["kind"] == "dynamic_date_time"
                    for candidate in candidates
                ))
                self.assertTrue(all(
                    candidate["preferenceID"].startswith("dynamic_")
                    for candidate in candidates
                ))

    def test_dynamic_candidate_ids_depend_on_reading_and_format_not_value(self):
        october = self.candidates(
            "kyou",
            timestamp="2026-10-31T12:00:00+09:00",
        )
        november = self.candidates(
            "kyou",
            timestamp="2026-11-01T12:00:00+09:00",
        )
        tomorrow = self.candidates(
            "ashita",
            timestamp="2026-10-31T12:00:00+09:00",
        )

        self.assertNotEqual(
            [candidate["value"] for candidate in october],
            [candidate["value"] for candidate in november],
        )
        self.assertEqual(
            [candidate["preferenceID"] for candidate in october],
            [candidate["preferenceID"] for candidate in november],
        )
        self.assertNotEqual(
            [candidate["preferenceID"] for candidate in october],
            [candidate["preferenceID"] for candidate in tomorrow],
        )

    def test_relative_dates_follow_local_calendar_boundaries(self):
        cases = (
            ("ashita", "2026-10-31T23:30:00+09:00", "Asia/Tokyo", "20261101"),
            ("ashita", "2026-12-31T23:30:00+09:00", "Asia/Tokyo", "20270101"),
            ("kinou", "2024-03-01T00:30:00+09:00", "Asia/Tokyo", "20240229"),
            ("kyou", "2026-11-01T00:30:00+09:00", "Asia/Tokyo", "20261101"),
            ("kyou", "2026-10-31T16:30:00Z", "Asia/Tokyo", "20261101"),
            ("kyou", "2026-10-31T16:30:00Z", "UTC", "20261031"),
        )
        for reading, timestamp, timezone, expected in cases:
            with self.subTest(
                reading=reading,
                timestamp=timestamp,
                timezone=timezone,
            ):
                values = [
                    candidate["value"]
                    for candidate in self.candidates(
                        reading,
                        timestamp=timestamp,
                        timezone=timezone,
                    )
                ]
                self.assertEqual(values[0], expected)

    def test_keeps_entered_dates_and_weekdays_static(self):
        for reading in ("9/1", "nichi"):
            with self.subTest(reading=reading):
                self.assertTrue(all(
                    isinstance(candidate, str)
                    for candidate in self.candidates(reading)
                ))

    def test_calendar_formats_have_value_independent_preference_ids(self):
        october = self.candidates(
            "calendar",
            timestamp="2026-10-31T12:00:00+09:00",
        )
        november = self.candidates(
            "calendar",
            timestamp="2026-11-01T12:00:00+09:00",
        )

        self.assertEqual(
            [candidate["preferenceID"] for candidate in october],
            [
                "dynamic_calendar:YYYYMMDD",
                "dynamic_calendar:M/D(E)",
            ],
        )
        self.assertEqual(
            [candidate["preferenceID"] for candidate in october],
            [candidate["preferenceID"] for candidate in november],
        )
        self.assertNotEqual(
            [candidate["value"] for candidate in october],
            [candidate["value"] for candidate in november],
        )

    def test_date_formats_are_defined_only_in_datetime_extension(self):
        datetime_source = (EXTENSIONS / "datetime.js").read_text()

        self.assertIn('const dateFormats =', datetime_source)
        self.assertIn('input === "calendar"', datetime_source)

    def test_swift_does_not_keep_a_second_datetime_candidate_generator(self):
        generator = (
            REPOSITORY
            / "Sources"
            / "MyIMECore"
            / "DateTimeCandidateGenerator.swift"
        )
        client_source = (
            REPOSITORY
            / "Sources"
            / "MyIMEMacOS"
            / "JavaScriptExtensionClient.swift"
        ).read_text()

        self.assertFalse(generator.exists())
        self.assertNotIn('"dateFormats"', client_source)
        self.assertNotIn('"timeFormats"', client_source)
        self.assertNotIn('"dateTimeFormats"', client_source)

    def test_search_destinations_are_defined_by_extensions(self):
        input_controller = (
            REPOSITORY
            / "Sources"
            / "MyIMEMacOS"
            / "InputController.swift"
        ).read_text()
        configuration = (
            REPOSITORY
            / "Sources"
            / "MyIMEMacOS"
            / "JavaScriptExtensionConfiguration.swift"
        ).read_text()
        web_search = (EXTENSIONS / "websearch.js").read_text()

        self.assertNotIn("WebSearchTemplate", input_controller)
        self.assertIn("@myim-url", web_search)

        # No page is looked up by default: none is bundled and the source
        # falls back to none, leaving it to the user's extension in use
        self.assertFalse((EXTENSIONS / "external-information.js").exists())
        for source in (input_controller, configuration):
            self.assertNotIn("wikipedia", source.lower())
        external_information, metadata = configuration.split(
            "static func externalInformationURL", 1
        )[1].split("private static func metadata", 1)
        self.assertIn(
            'metadata("myim-url", in: externalInformationFileName)',
            external_information,
        )
        self.assertNotIn("??", external_information)
        self.assertIn(
            "guard JavaScriptExtensionClient.isEnabled(fileName: fileName)",
            metadata,
        )

    def test_features_do_not_read_their_former_switches(self):
        sources = "\n".join(
            path.read_text(encoding="utf-8")
            for path in sorted((REPOSITORY / "Sources").rglob("*.swift"))
        )
        # ExternalInformationPanelEnabled is not among them: it is read once,
        # to leave the user's page out of use when it was turned off
        for key in (
            "NextInputPredictionEnabled",
            "EnglishCompletionEnabled",
            "JapaneseEnglishCandidatesEnabled",
            "AppleTranslationEnabled",
            "WebSearchEnabled",
            "SystemDictionaryPreviewEnabled",
            "FuzzySuggestionsEnabled",
            "DateTimeCandidatesEnabled",
            "SKKModeEnabled",
        ):
            with self.subTest(key=key):
                self.assertNotIn(f'"{key}"', sources)


if __name__ == "__main__":
    unittest.main()


class CalendarRangeFormatTests(unittest.TestCase):
    def formats(self, start, end, timezone="Asia/Tokyo", edit=lambda text: text):
        script = edit((EXTENSIONS / "datetime.js").read_text(encoding="utf-8"))
        runner = f"""
eval({json.dumps(script)})
process.stdout.write(JSON.stringify(calendarRangeFormats({{
  input: "calendar",
  timestamp: "2026-09-20T00:00:00+09:00",
  settings: {{}},
  parameters: {{ start: {json.dumps(start)}, end: {json.dumps(end)} }}
}})))
"""
        environment = os.environ.copy()
        environment["TZ"] = timezone
        completed = subprocess.run(
            ["node", "-e", runner],
            check=True,
            capture_output=True,
            text=True,
            env=environment,
        )
        return json.loads(completed.stdout)

    def test_formats_both_ends_with_weekdays_from_the_dates(self):
        formats = self.formats("2026-12-01", "2026-12-04")
        self.assertEqual([candidate["value"] for candidate in formats], [
            "12/1〜12/4",
            "2026/12/1〜2026/12/4",
            "12月1日〜12月4日",
            "12/1(火)〜12/4(金)",
        ])
        self.assertEqual([candidate["preferenceID"] for candidate in formats], [
            "dynamic_calendar:range:short",
            "dynamic_calendar:range:year",
            "dynamic_calendar:range:long",
            "dynamic_calendar:range:weekday",
        ])

    def test_ranges_crossing_a_year_always_show_the_years(self):
        formats = self.formats("2026-12-30", "2027-01-03")
        self.assertEqual([candidate["value"] for candidate in formats], [
            "2026/12/30〜2027/1/3",
            "2026年12月30日〜2027年1月3日",
            "2026/12/30(水)〜2027/1/3(日)",
        ])
        self.assertEqual(formats[0]["preferenceID"], "dynamic_calendar:range:year")

    def test_days_are_not_moved_by_the_time_zone(self):
        for timezone in ("Asia/Tokyo", "America/Los_Angeles", "UTC"):
            with self.subTest(timezone=timezone):
                self.assertEqual(
                    self.formats("2026-12-01", "2026-12-04", timezone)[0]["value"],
                    "12/1〜12/4",
                )

    def test_rejects_invalid_or_reversed_days(self):
        self.assertEqual(self.formats("2026-12-04", "2026-12-01"), [])
        self.assertEqual(self.formats("2026-02-30", "2026-03-01"), [])
        self.assertEqual(self.formats("12/1", "12/4"), [])

    def test_the_separator_and_formats_are_defined_in_javascript(self):
        def edit(text):
            return text.replace(
                'const calendarRangeSeparator = "〜"',
                'const calendarRangeSeparator = " - "',
            ).replace(
                "const calendarRangeFormatDefinitions = [",
                "const calendarRangeFormatDefinitions = [\n"
                '  { id: "dot", start: "M.D", end: "M.D", separator: "~" },',
            )

        values = [
            candidate["value"]
            for candidate in self.formats("2026-12-01", "2026-12-04", edit=edit)
        ]
        self.assertIn("12/1 - 12/4", values)
        self.assertIn("12.1~12.4", values)
