from datetime import date
import importlib.util
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
INITIAL = """# 実装履歴

## 2026-12-06

### 前日の作業

- 前日の本文

## 更新方針

- 方針の本文
"""


class HistoryTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.history = self.root / "HISTORY.md"
        self.history.write_text(INITIAL, encoding="utf-8")
        bin_path = self.root / "bin"
        bin_path.mkdir()
        fake_date = bin_path / "date"
        fake_date.write_text(
            '#!/bin/sh\n[ "$TZ:$1" = Asia/Tokyo:+%F ] || exit 2\n'
            'printf "%s\\n" "$HISTORY_TEST_DATE"\n'
        )
        fake_date.chmod(0o755)
        self.env = {
            **os.environ, "PATH": f"{bin_path}:{os.environ['PATH']}",
            "TZ": "America/Los_Angeles", "HISTORY_TEST_DATE": "2026-12-06",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
        }
        for name in (
            "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
            "MYIM_HISTORY_PREVIOUS_DAY_REASON", "MYIM_HISTORY_MINOR_DOCS_REASON",
        ):
            self.env.pop(name, None)
        self.run_cmd("git", "init", "-q")
        self.run_cmd("git", "config", "user.name", "History Test")
        self.run_cmd("git", "config", "user.email", "history@example.invalid")
        for path in (
            "Scripts/update-history.sh", "Scripts/verify-history.sh",
            "Scripts/setup-history-hook.sh", "Scripts/lib/history.py",
            ".githooks/pre-commit",
        ):
            destination = self.root / path
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / path, destination)
        self.source = self.root / "Sources" / "example.swift"
        self.source.parent.mkdir()
        self.source.write_text("let version = 1\n")
        self.run_cmd("git", "add", "HISTORY.md", "Sources", ".githooks", "Scripts")
        self.run_cmd("git", "commit", "-qm", "初期状態")
        self.env["HISTORY_TEST_DATE"] = "2026-12-07"

    def run_cmd(self, *args, stdin=None, success=True):
        process = subprocess.run(
            args, cwd=self.root, env=self.env, input=stdin, text=True,
            capture_output=True, timeout=10,
        )
        self.assertEqual(process.returncode == 0, success, process.stdout + process.stderr)
        return process.stdout + process.stderr

    def update(self, title="変更", body="- 当日の実装を追加\n", success=True):
        return self.run_cmd("Scripts/update-history.sh", title, stdin=body, success=success)

    def verify(self, *args, success=True):
        return self.run_cmd("Scripts/verify-history.sh", *args, success=success)

    def stage_source(self):
        self.source.write_text("let version = 2\n")
        self.run_cmd("git", "add", "Sources")

    def stage_history(self):
        self.run_cmd("git", "add", "HISTORY.md")

    def test_appends_on_same_day_then_next_day_before_footer(self):
        self.update("最初", "- 一行目\n- 二行目に `code` と $()\n")
        self.update("続き", "- 同日の二つ目\n")
        self.env["HISTORY_TEST_DATE"] = "2026-12-08"
        self.update("翌日", "- 翌日の変更\n")
        contents = self.history.read_text()
        self.assertEqual(contents.count("## 2026-12-07"), 1)
        self.assertEqual(contents.count("## 2026-12-08"), 1)
        self.assertIn("- 二行目に `code` と $()", contents)
        self.assertLess(contents.index("### 続き"), contents.index("## 2026-12-08"))
        self.assertLess(contents.index("### 翌日"), contents.index("## 更新方針"))
        self.assertTrue(contents.startswith(INITIAL.split("## 更新方針")[0]))
        self.verify("--working-tree")

    def test_empty_invalid_or_locked_input_is_not_written(self):
        for body in (" \n", "#### 見出しのみ\n", "<!-- コメント -->", "## 2026-12-07\n本文"):
            with self.subTest(body=body):
                self.update(body=body, success=False)
                self.assertEqual(self.history.read_text(), INITIAL)
        lock = self.root / ".history-update.lock"
        lock.mkdir()
        self.assertIn("進行中", self.update(success=False))
        self.assertEqual(self.history.read_text(), INITIAL)

    def test_parallel_external_edit_and_replace_failure_keep_the_original(self):
        spec = importlib.util.spec_from_file_location("myim_history", ROOT / "Scripts/lib/history.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        edited = INITIAL + "\n- 並行編集の記録\n"
        with patch.object(module.os, "fsync", side_effect=lambda _: self.history.write_text(edited)):
            with self.assertRaisesRegex(module.HistoryError, "並行編集"):
                module.update(self.history, "変更", "- 本文", date(2026, 12, 7))
        self.assertEqual(self.history.read_text(), edited)
        with patch.object(module.os, "replace", side_effect=OSError("write failed")):
            with self.assertRaisesRegex(OSError, "write failed"):
                module.update(self.history, "変更", "- 本文", date(2026, 12, 7))
        self.assertEqual(self.history.read_text(), edited)
        self.assertFalse(list(self.root.glob(".history-*")))

    def test_invalid_dates_are_rejected_without_editing(self):
        for headings in (
            "## 2026/12/07", "##2026-12-07", "## 2026-02-29",
            "## 2026-12-06\n## 2026-12-06", "## 2026-12-06\n## 2026-12-05",
            "## 2026-12-08", "## 2026-12-06\n## 更新方針\n## 2026-12-07",
        ):
            with self.subTest(headings=headings):
                text = f"# 履歴\n\n{headings}\n"
                self.history.write_text(text)
                self.stage_history()
                self.verify(success=False)
                self.update(success=False)
                self.assertEqual(self.history.read_text(), text)

    def test_requires_real_staged_body_for_code_changes(self):
        self.stage_source()
        self.assertIn("git add HISTORY.md", self.verify(success=False))
        self.history.write_text(INITIAL.replace("## 更新方針", "## 2026-12-07\n\n### 空\n\n## 更新方針"))
        self.stage_history()
        self.verify(success=False)
        self.update()
        self.verify(success=False)
        self.stage_history()
        self.history.write_text("作業ツリーのみの編集\n")
        self.verify()

    def test_wrong_day_is_rejected_even_when_today_has_new_text(self):
        self.stage_source()
        self.history.write_text(INITIAL.replace("## 更新方針", "- 誤った日の追記\n\n## 更新方針"))
        self.update()
        self.stage_history()
        self.assertIn("2026-12-06", self.verify(success=False))
        self.assertIn("日跨ぎ", self.verify("--allow-previous-day", "日跨ぎ"))

    def test_midnight_does_not_rewrite_and_requires_reason_for_previous_day(self):
        self.stage_source()
        self.update()
        self.stage_history()
        before = self.history.read_bytes()
        self.env["HISTORY_TEST_DATE"] = "2026-12-08"
        self.assertIn("2026-12-08", self.verify(success=False))
        self.env["MYIM_HISTORY_PREVIOUS_DAY_REASON"] = "作業完了後に日付が変わったため"
        self.assertIn("作業完了後", self.verify())
        self.assertEqual(self.history.read_bytes(), before)
        self.env["HISTORY_TEST_DATE"] = "2026-12-09"
        self.verify(success=False)

    def test_history_only_and_light_document_corrections(self):
        self.verify()
        self.history.write_text(INITIAL.replace("前日の本文", "前日の誤字を訂正"))
        self.stage_history()
        self.verify()
        (self.root / "AGENTS.md").write_text("説明を修正\n")
        self.run_cmd("git", "add", "AGENTS.md")
        self.verify(success=False)
        self.verify("--minor-docs-reason", "誤字の訂正")
        self.stage_source()
        self.verify("--minor-docs-reason", "誤字の訂正", success=False)

    def test_unprotected_files_and_blank_only_document_diff_need_no_history(self):
        self.run_cmd("git", "mv", "Sources/example.swift", "Sources/renamed.swift")
        self.verify(success=False)
        self.run_cmd("git", "mv", "Sources/renamed.swift", "Sources/example.swift")
        (self.root / ".gitignore").write_text("test-cache/\n")
        self.run_cmd("git", "add", ".gitignore")
        self.verify()
        design = self.root / "DESIGN.md"
        design.write_text("設計の説明\n")
        self.run_cmd("git", "add", "DESIGN.md")
        self.run_cmd("git", "commit", "-qm", "文書の初期状態")
        design.write_text("設計の説明  \n\n")
        self.run_cmd("git", "add", "DESIGN.md")
        self.verify()

    def test_hook_blocks_commit_then_accepts_correct_staged_history(self):
        self.run_cmd("Scripts/setup-history-hook.sh")
        self.assertEqual(self.run_cmd("git", "config", "--get", "core.hooksPath").strip(), ".githooks")
        self.stage_source()
        self.run_cmd("git", "commit", "-qm", "実装変更", success=False)
        self.update()
        self.stage_history()
        self.run_cmd("git", "commit", "-qm", "実装と履歴")

    def test_setup_preserves_existing_hooks_and_configuration(self):
        hook = self.root / ".git/hooks/pre-commit"
        hook.write_text("#!/bin/sh\nexit 0\n")
        hook.chmod(0o755)
        self.run_cmd("Scripts/setup-history-hook.sh", success=False)
        self.assertEqual(hook.read_text(), "#!/bin/sh\nexit 0\n")
        self.run_cmd("git", "config", "core.hooksPath", "existing")
        self.run_cmd("Scripts/setup-history-hook.sh", success=False)
        self.assertEqual(self.run_cmd("git", "config", "--get", "core.hooksPath").strip(), "existing")


if __name__ == "__main__":
    unittest.main()
