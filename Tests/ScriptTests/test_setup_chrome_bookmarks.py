import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).parents[2]
SETUP = ROOT / "Scripts" / "setup-chrome-bookmarks.sh"


class SetupChromeBookmarksTests(unittest.TestCase):
    """Runs the setup against a made-up myim.app and home, never the real
    Chrome: finding Chrome and opening pages are replaced"""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        base = Path(self.directory.name)
        self.home = base / "home"
        self.home.mkdir()
        self.app = base / "myim.app"
        resources = self.app / "Contents" / "Resources"
        helpers = self.app / "Contents" / "Helpers"
        (resources / "chrome-extension").mkdir(parents=True)
        helpers.mkdir(parents=True)
        shutil.copytree(ROOT / "ChromeExtension" / "myim-bookmarks",
                        resources / "chrome-extension" / "myim-bookmarks")
        for name in ["setup-chrome-bookmarks.sh", "install-chrome-bookmark-host.sh"]:
            shutil.copy(ROOT / "Scripts" / name, resources / name)
        host = helpers / "myim-bookmark-host"
        host.write_text("#!/bin/sh\n")
        host.chmod(0o755)
        self.opened = base / "opened.log"
        self.opener = base / "opener.sh"
        self.opener.write_text(f'#!/bin/sh\necho "$@" >> "{self.opened}"\n')
        self.opener.chmod(0o755)

    def tearDown(self):
        self.directory.cleanup()

    def run_setup(self, *arguments, chrome="1"):
        environment = dict(
            os.environ,
            HOME=str(self.home),
            MYIM_SETUP_CHROME_INSTALLED=chrome,
            MYIM_SETUP_OPEN_COMMAND=str(self.opener),
        )
        result = subprocess.run(
            ["/bin/zsh", str(SETUP), "--app", str(self.app), *arguments],
            env=environment, capture_output=True, text=True, check=False,
        )
        lines = dict(
            line.split("=", 1) for line in result.stdout.splitlines() if line.startswith("CHROME_BOOKMARKS")
        )
        return result.returncode, lines

    def opened_count(self):
        return len(self.opened.read_text().splitlines()) if self.opened.exists() else 0

    def test_the_first_setup_opens_the_pages_once(self):
        status, lines = self.run_setup()
        self.assertEqual(status, 0)
        self.assertEqual(lines["CHROME_BOOKMARKS"], "setup-opened")
        self.assertEqual(lines["CHROME_BOOKMARKS_HOST_VERIFIED"], "1")
        extension = self.home / "Library/Application Support/myim/chrome-extension/myim-bookmarks"
        self.assertTrue((extension / "manifest.json").exists())
        self.assertEqual(self.opened_count(), 2)
        # An update does not open them again while nothing was synced
        status, lines = self.run_setup()
        self.assertEqual(lines["CHROME_BOOKMARKS"], "extension-not-added")
        self.assertEqual(self.opened_count(), 2)

    def test_synced_bookmarks_open_nothing_and_settings_always_open(self):
        synced = self.home / "Library/Application Support/myim/bookmarks"
        synced.mkdir(parents=True)
        (synced / "profile.json").write_text("{}")
        status, lines = self.run_setup()
        self.assertEqual(lines["CHROME_BOOKMARKS"], "ready")
        self.assertEqual(self.opened_count(), 0)
        status, lines = self.run_setup("--open")
        self.assertEqual(lines["CHROME_BOOKMARKS"], "setup-opened")
        self.assertEqual(self.opened_count(), 2)

    def test_without_chrome_the_setup_is_skipped_without_failing(self):
        status, lines = self.run_setup(chrome="0")
        self.assertEqual(status, 0)
        self.assertEqual(lines["CHROME_BOOKMARKS"], "chrome-not-installed")
        self.assertFalse((self.home / "Library/Application Support/Google").exists())


if __name__ == "__main__":
    unittest.main()
