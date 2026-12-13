import json
import os
import plistlib
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

from test_chrome_bookmark_sync import built_host


ROOT = Path(__file__).parents[2]
CLEANUP = ROOT / "Scripts" / "remove-firefox-integration.sh"
EXTENSION_ID = "myim-bookmarks@sendarionn.github.io"
HOST_NAME = "io.github.sendarionn.myim.bookmarks"


def host_manifest(path, extension_id=EXTENSION_ID, host="/Applications/x/myim-bookmark-host"):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({
        "name": HOST_NAME, "type": "stdio", "path": host,
        "allowed_extensions": [extension_id],
    }))


class RemoveFirefoxIntegrationTests(unittest.TestCase):
    """Runs the cleanup against a made-up home and preferences domain, never
    the real ones"""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.home = Path(self.directory.name) / "home"
        self.support = self.home / "Library/Application Support/myim"
        self.host = self.home / "Library/Application Support/Mozilla/NativeMessagingHosts" / f"{HOST_NAME}.json"
        self.domain = f"io.github.sendarionn.myim.cleanup-test-{os.getpid()}-{id(self)}"

    def tearDown(self):
        subprocess.run(["/usr/bin/defaults", "delete", self.domain], capture_output=True)
        # The deleted domain leaves an empty file
        (Path.home() / "Library/Preferences" / f"{self.domain}.plist").unlink(missing_ok=True)
        self.directory.cleanup()

    def run_cleanup(self, *arguments, env=None):
        completed = subprocess.run(
            ["/bin/zsh", str(CLEANUP), *arguments], capture_output=True, text=True,
            env=dict(os.environ, HOME=str(self.home), MYIM_FIREFOX_DEV_DOMAIN=self.domain,
                     **(env or {})),
        )
        lines = dict(line.split("=", 1) for line in completed.stdout.splitlines() if "=" in line)
        return completed.returncode, lines

    def write_policies(self, policies):
        with tempfile.NamedTemporaryFile(suffix=".plist", delete=False) as file:
            plistlib.dump(policies, file)
        subprocess.run(["/usr/bin/defaults", "import", self.domain, file.name], check=True)
        os.unlink(file.name)

    def policies(self):
        exported = subprocess.run(["/usr/bin/defaults", "export", self.domain, "-"],
                                  capture_output=True, check=True).stdout
        return plistlib.loads(exported)

    def myim_policies(self, **extra):
        return {
            "EnterprisePoliciesEnabled": True,
            "ExtensionSettings": {EXTENSION_ID: {"installation_mode": "force_installed",
                                                 "install_url": "file:///x.xpi"}},
            "Preferences": {"xpinstall.signatures.required": {"Value": False, "Status": "locked"}},
            **extra,
        }

    def test_myims_firefox_files_are_removed_and_chromes_are_kept(self):
        host_manifest(self.host)
        (self.support / "firefox-extension").mkdir(parents=True)
        for folder in ("bookmarks", "history"):
            (self.support / folder).mkdir()
            for name in ("firefox-p1.json", "firefox-p1.partial-s1.json", "p1.json"):
                (self.support / folder / name).write_text("{}")
        credentials = self.support / "credentials"
        credentials.write_text("x")

        status, lines = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_CLEANUP_HOST"], "removed")
        self.assertEqual(lines["FIREFOX_CLEANUP_EXTENSION"], "removed")
        self.assertEqual(lines["FIREFOX_CLEANUP_SYNCED"], "4")
        self.assertFalse(self.host.exists())
        self.assertFalse((self.support / "firefox-extension").exists())
        for folder in ("bookmarks", "history"):
            self.assertEqual(os.listdir(self.support / folder), ["p1.json"])
        self.assertEqual(credentials.read_text(), "x")

    def test_a_host_registered_by_something_else_is_kept(self):
        host_manifest(self.host, extension_id="other@example")
        status, lines = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_CLEANUP_HOST"], "kept-not-myim")
        self.assertTrue(self.host.exists())

    def test_only_myims_developer_edition_policies_are_removed(self):
        policies = self.myim_policies()
        policies["ExtensionSettings"]["other@example"] = {"installation_mode": "allowed"}
        policies["Preferences"]["browser.startup.homepage"] = {"Value": "about:blank"}
        self.write_policies(policies)

        status, lines = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertEqual(lines["FIREFOX_CLEANUP_DEV_EDITION_EXTENSION"], "removed")
        self.assertEqual(lines["FIREFOX_CLEANUP_DEV_EDITION_SIGNATURES"], "restored")
        self.assertEqual(self.policies(), {
            "EnterprisePoliciesEnabled": True,
            "ExtensionSettings": {"other@example": {"installation_mode": "allowed"}},
            "Preferences": {"browser.startup.homepage": {"Value": "about:blank"}},
        })

    def test_emptied_policies_are_removed_and_enabling_is_kept(self):
        self.write_policies(self.myim_policies())
        status, _ = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertEqual(self.policies(), {"EnterprisePoliciesEnabled": True})

    def test_signatures_required_otherwise_are_not_myims(self):
        self.write_policies({"Preferences": {
            "xpinstall.signatures.required": {"Value": False, "Status": "default"}}})
        status, lines = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertNotIn("FIREFOX_CLEANUP_DEV_EDITION_SIGNATURES", lines)
        self.assertIn("xpinstall.signatures.required", self.policies()["Preferences"])

    def test_nothing_to_remove_does_nothing(self):
        status, lines = self.run_cleanup()
        self.assertEqual(status, 0)
        self.assertEqual(lines, {})

    def test_the_system_registration_is_removed_with_system(self):
        hosts = Path(self.directory.name) / "system"
        host_manifest(hosts / f"{HOST_NAME}.json")
        (self.support / "bookmarks").mkdir(parents=True)
        (self.support / "bookmarks" / "firefox-p1.json").write_text("{}")
        status, lines = self.run_cleanup("--system", env={"MYIM_FIREFOX_SYSTEM_HOSTS": str(hosts)})
        self.assertEqual(status, 0)
        self.assertEqual(lines, {"FIREFOX_CLEANUP_HOST": "removed"})
        self.assertFalse((hosts / f"{HOST_NAME}.json").exists())
        # --system touches only the registration
        self.assertTrue((self.support / "bookmarks" / "firefox-p1.json").exists())

    def test_install_and_the_package_run_it(self):
        build = (ROOT / "Scripts/build-macos-ime.sh").read_text()
        self.assertIn("remove-firefox-integration.sh", build)
        self.assertIn('Contents/Resources/remove-firefox-integration.sh"',
                      (ROOT / "Scripts/install-macos-im.sh").read_text())
        self.assertIn("remove-firefox-integration.sh\" --system",
                      (ROOT / "packaging/scripts/postinstall").read_text())
        for name in ("setup-firefox-bookmarks.sh", "install-firefox-bookmark-host.sh",
                     "build-firefox-extension.sh", "sign-firefox-extension.sh"):
            self.assertFalse((ROOT / "Scripts" / name).exists(), name)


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

    def test_the_host_refuses_firefoxs_messages(self):
        self.assertIsNotNone(self.host)
        with tempfile.TemporaryDirectory() as root:
            for browser in ["firefox", "safari"]:
                reply = self.send(root, {
                    "type": "replaceBookmarks", "browser": browser, "profileID": "p1",
                    "profileName": "Default",
                    "bookmarks": [{"title": browser, "url": "https://example.com",
                                   "folderPath": ""}],
                })
                self.assertEqual(reply["error"], "invalid-message", browser)
            reply = self.send(root, {
                "type": "replaceHistory", "browser": "firefox", "profileID": "p1",
                "profileName": "Default", "syncID": "s1", "chunkIndex": 0, "isFinal": True,
                "entries": [{"url": "https://example.com", "title": "x",
                             "lastVisitTime": 1000, "visitCount": 1}],
            })
            self.assertFalse(reply["ok"])
            reply = self.send(root, {
                "type": "replaceBookmarks", "browser": "chrome", "profileID": "p1",
                "profileName": "Default", "bookmarks": [],
            })
            self.assertEqual(reply, {"ok": True, "count": 0})
            self.assertEqual(os.listdir(Path(root) / "bookmarks"), ["p1.json"])


if __name__ == "__main__":
    unittest.main()
