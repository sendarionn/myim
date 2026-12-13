import json
import os
import plistlib
import shutil
import struct
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

from test_chrome_bookmark_sync import built_host


ROOT = Path(__file__).parents[2]
EXTENSION = ROOT / "ChromeExtension" / "myim-bookmarks"
SETUP = ROOT / "Scripts" / "setup-firefox-bookmarks.sh"
CHROME_SETUP = ROOT / "Scripts" / "setup-chrome-bookmarks.sh"
BUILD = ROOT / "Scripts" / "build-firefox-extension.sh"
GECKO_ID = "myim-bookmarks@sendarionn.github.io"
HOST_NAME = "io.github.sendarionn.myim.bookmarks"


class FirefoxManifestTests(unittest.TestCase):
    def test_firefox_manifest_uses_scripts_and_a_fixed_id(self):
        manifest = json.loads((EXTENSION / "manifest.firefox.json").read_text())
        self.assertEqual(manifest["manifest_version"], 3)
        self.assertEqual(manifest["browser_specific_settings"]["gecko"]["id"], GECKO_ID)
        self.assertEqual(manifest["background"],
                         {"scripts": ["browser-api.js", "background.js"]})
        self.assertNotIn("service_worker", manifest["background"])
        self.assertEqual(sorted(manifest["permissions"]),
                         ["bookmarks", "nativeMessaging", "storage"])
        self.assertEqual(manifest["optional_permissions"], ["history", "tabs"])
        self.assertEqual(manifest["options_ui"]["page"], "options.html")
        self.assertNotIn("key", manifest)

    def test_both_manifests_share_the_version_and_the_files(self):
        chrome = json.loads((EXTENSION / "manifest.json").read_text())
        firefox = json.loads((EXTENSION / "manifest.firefox.json").read_text())
        self.assertEqual(chrome["version"], firefox["version"])
        self.assertEqual(chrome["background"], {"service_worker": "background.js"})
        self.assertIn('importScripts("browser-api.js")',
                      (EXTENSION / "background.js").read_text())
        self.assertIn('<script src="browser-api.js"></script>',
                      (EXTENSION / "options.html").read_text())

    def test_the_build_makes_a_folder_and_an_xpi_with_firefoxs_manifest(self):
        with tempfile.TemporaryDirectory() as output:
            subprocess.run(["/bin/zsh", str(BUILD), "--output", output],
                           check=True, capture_output=True)
            folder = Path(output) / "myim-bookmarks"
            self.assertEqual(json.loads((folder / "manifest.json").read_text()),
                             json.loads((EXTENSION / "manifest.firefox.json").read_text()))
            with zipfile.ZipFile(Path(output) / "myim-bookmarks.xpi") as xpi:
                names = set(xpi.namelist())
                manifest = json.loads(xpi.read("manifest.json"))
            self.assertEqual(names, {"manifest.json", "background.js", "browser-api.js",
                                     "options.html", "options.js"})
            self.assertEqual(manifest["browser_specific_settings"]["gecko"]["id"], GECKO_ID)


class SetupFirefoxBookmarksTests(unittest.TestCase):
    """Runs the setup against a made-up myim.app and home, never the real
    Firefox: finding Firefox and opening pages are replaced"""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        base = Path(self.directory.name)
        self.home = base / "home"
        self.home.mkdir()
        self.app = base / "myim.app"
        self.resources = self.app / "Contents" / "Resources"
        helpers = self.app / "Contents" / "Helpers"
        helpers.mkdir(parents=True)
        self.resources.mkdir(parents=True)
        subprocess.run(["/bin/zsh", str(BUILD), "--output",
                        str(self.resources / "firefox-extension")],
                       check=True, capture_output=True)
        (self.resources / "chrome-extension").mkdir()
        shutil.copytree(EXTENSION, self.resources / "chrome-extension" / "myim-bookmarks")
        for name in ["setup-firefox-bookmarks.sh", "install-firefox-bookmark-host.sh",
                     "setup-chrome-bookmarks.sh", "install-chrome-bookmark-host.sh"]:
            shutil.copy(ROOT / "Scripts" / name, self.resources / name)
        self.host = helpers / "myim-bookmark-host"
        self.host.write_text("#!/bin/sh\n")
        self.host.chmod(0o755)
        self.opened = base / "opened.log"
        self.opener = base / "opener.sh"
        self.opener.write_text(f'#!/bin/sh\necho "$@" >> "{self.opened}"\n')
        self.opener.chmod(0o755)
        self.domain = f"io.github.sendarionn.myim.setup-test-{os.getpid()}-{id(self)}"

    def tearDown(self):
        subprocess.run(["/usr/bin/defaults", "delete", self.domain], capture_output=True)
        # The deleted domain leaves an empty file
        (Path.home() / "Library/Preferences" / f"{self.domain}.plist").unlink(missing_ok=True)
        self.directory.cleanup()

    def policies(self):
        exported = subprocess.run(["/usr/bin/defaults", "export", self.domain, "-"],
                                  capture_output=True, check=True).stdout
        return plistlib.loads(exported)

    def test_developer_edition_gets_the_unsigned_extension_by_its_policies(self):
        subprocess.run(["/usr/bin/defaults", "write", self.domain, "ExtensionSettings",
                        "-dict-add", "other@example", "{installation_mode = allowed; }"],
                       check=True)
        status, lines = self.run_setup(firefox="", developer="/Applications/Firefox Developer Edition.app")
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_BOOKMARKS_DEV_EDITION"], "configured")
        self.assertEqual(lines["FIREFOX_BOOKMARKS"], "developer-edition-restart")
        self.assertEqual(self.opened_lines(), [])
        policies = self.policies()
        self.assertIs(policies["EnterprisePoliciesEnabled"], True)
        self.assertIs(policies["Preferences"]["xpinstall.signatures.required"]["Value"], False)
        self.assertEqual(policies["Preferences"]["xpinstall.signatures.required"]["Status"], "locked")
        setting = policies["ExtensionSettings"][GECKO_ID]
        self.assertEqual(setting["installation_mode"], "force_installed")
        # Other policies stay
        self.assertEqual(policies["ExtensionSettings"]["other@example"]["installation_mode"], "allowed")
        xpi = Path(lines["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"])
        self.assertEqual(setting["install_url"], "file://" + str(xpi).replace(" ", "%20"))
        with zipfile.ZipFile(xpi) as archive:
            manifest = json.loads(archive.read("manifest.json"))
        self.assertEqual(manifest["browser_specific_settings"]["gecko"]["id"], GECKO_ID)
        # The Firefox host is registered for it too
        self.assertEqual(self.host_manifest("firefox")["allowed_extensions"], [GECKO_ID])

    def test_the_same_extension_keeps_its_address_and_a_changed_one_gets_a_new_one(self):
        developer = "/Applications/Firefox Developer Edition.app"
        _, first = self.run_setup(firefox="", developer=developer)
        _, again = self.run_setup(firefox="", developer=developer)
        self.assertEqual(first["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"],
                         again["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"])
        background = self.resources / "firefox-extension" / "myim-bookmarks" / "background.js"
        background.write_text(background.read_text() + "\n// changed\n")
        _, changed = self.run_setup(firefox="", developer=developer)
        self.assertNotEqual(first["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"],
                            changed["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"])
        self.assertFalse(Path(first["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"]).exists())
        self.assertIn(changed["FIREFOX_BOOKMARKS_DEV_EDITION_XPI"].replace(" ", "%20"),
                      self.policies()["ExtensionSettings"][GECKO_ID]["install_url"])

    def test_release_firefox_alone_writes_no_policies(self):
        self.run_setup()
        result = subprocess.run(["/usr/bin/defaults", "read", self.domain],
                                capture_output=True)
        self.assertNotEqual(result.returncode, 0)

    def run_setup(self, *arguments, firefox="/Applications/Firefox.app", script=SETUP,
                  prefix="FIREFOX_BOOKMARKS", developer=""):
        environment = dict(
            os.environ,
            HOME=str(self.home),
            MYIM_SETUP_FIREFOX_APP=firefox,
            # Never the real Developer Edition or its preferences
            MYIM_SETUP_FIREFOX_DEV_APP=developer,
            MYIM_SETUP_FIREFOX_DEV_DOMAIN=self.domain,
            MYIM_SETUP_CHROME_INSTALLED="1",
            MYIM_SETUP_OPEN_COMMAND=str(self.opener),
        )
        result = subprocess.run(
            ["/bin/zsh", str(script), "--app", str(self.app), *arguments],
            env=environment, capture_output=True, text=True, check=False,
        )
        lines = dict(line.split("=", 1) for line in result.stdout.splitlines()
                     if line.startswith(prefix))
        return result.returncode, lines

    def opened_lines(self):
        return self.opened.read_text().splitlines() if self.opened.exists() else []

    def host_manifest(self, browser):
        directory = {
            "firefox": "Library/Application Support/Mozilla/NativeMessagingHosts",
            "chrome": "Library/Application Support/Google/Chrome/NativeMessagingHosts",
        }[browser]
        return json.loads((self.home / directory / f"{HOST_NAME}.json").read_text())

    def test_without_firefox_nothing_is_done(self):
        status, lines = self.run_setup(firefox="")
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_BOOKMARKS"], "firefox-not-installed")
        self.assertEqual(self.opened_lines(), [])

    def test_the_first_setup_registers_the_host_and_opens_about_debugging_once(self):
        status, lines = self.run_setup()
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_BOOKMARKS"], "setup-opened")
        self.assertEqual(lines["FIREFOX_BOOKMARKS_HOST_VERIFIED"], "1")
        self.assertEqual(lines["FIREFOX_BOOKMARKS_SIGNED_XPI"], "none")
        manifest = self.host_manifest("firefox")
        self.assertEqual(manifest["allowed_extensions"], [GECKO_ID])
        self.assertNotIn("allowed_origins", manifest)
        self.assertEqual(manifest["path"], str(self.host))
        extension = self.home / "Library/Application Support/myim/firefox-extension/myim-bookmarks"
        self.assertIn("gecko", (extension / "manifest.json").read_text())
        opened = self.opened_lines()
        self.assertEqual(len(opened), 2)
        self.assertIn("about:debugging#/runtime/this-firefox", opened[0])
        status, lines = self.run_setup()
        self.assertEqual(lines["FIREFOX_BOOKMARKS"], "extension-not-added")
        self.assertEqual(len(self.opened_lines()), 2)

    def test_a_signed_xpi_is_opened_for_installing(self):
        signed = self.resources / "firefox-extension" / "myim-bookmarks-signed.xpi"
        signed.write_bytes(b"signed")
        status, lines = self.run_setup()
        self.assertTrue(lines["FIREFOX_BOOKMARKS_SIGNED_XPI"].endswith("myim-bookmarks-signed.xpi"))
        self.assertEqual(len(self.opened_lines()), 1)
        self.assertIn("myim-bookmarks-signed.xpi", self.opened_lines()[0])

    def test_firefox_and_chrome_registrations_and_syncs_are_separate(self):
        self.run_setup(prefix="CHROME_BOOKMARKS", script=CHROME_SETUP)
        chrome_before = self.host_manifest("chrome")
        self.run_setup()
        self.assertEqual(self.host_manifest("chrome"), chrome_before)
        self.assertIn("allowed_origins", chrome_before)
        synced = self.home / "Library/Application Support/myim/bookmarks"
        synced.mkdir(parents=True)
        (synced / "firefox-p1.json").write_text("{}")
        _, firefox = self.run_setup()
        _, chrome = self.run_setup(prefix="CHROME_BOOKMARKS", script=CHROME_SETUP)
        self.assertEqual(firefox["FIREFOX_BOOKMARKS_SYNCED"], "1")
        # Firefox's sync does not count as Chrome's
        self.assertEqual(chrome["CHROME_BOOKMARKS_SYNCED"], "0")


class FirefoxHostMessageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.host = built_host()

    def send(self, root, message):
        payload = json.dumps(message).encode()
        result = subprocess.run(
            [str(self.host)], input=struct.pack("<I", len(payload)) + payload,
            capture_output=True, check=False,
            env=dict(os.environ, MYIM_BOOKMARK_DIRECTORY=str(Path(root) / "bookmarks"),
                     MYIM_HISTORY_DIRECTORY=str(Path(root) / "history")),
        )
        length = struct.unpack("<I", result.stdout[:4])[0]
        return json.loads(result.stdout[4:4 + length])

    def test_the_same_host_keeps_firefoxs_profiles_apart_from_chromes(self):
        self.assertIsNotNone(self.host)
        with tempfile.TemporaryDirectory() as root:
            for browser in ["chrome", "firefox"]:
                reply = self.send(root, {
                    "type": "replaceBookmarks", "browser": browser, "profileID": "p1",
                    "profileName": "Default",
                    "bookmarks": [{"title": browser, "url": "https://example.com",
                                   "folderPath": ""}],
                })
                self.assertEqual(reply, {"ok": True, "count": 1})
            self.assertEqual(sorted(os.listdir(Path(root) / "bookmarks")),
                             ["firefox-p1.json", "p1.json"])
            reply = self.send(root, {"type": "replaceBookmarks", "browser": "safari",
                                     "profileID": "p1", "profileName": "x", "bookmarks": []})
            self.assertEqual(reply["error"], "invalid-message")


if __name__ == "__main__":
    unittest.main()
