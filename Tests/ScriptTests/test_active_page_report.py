import json
import subprocess
import unittest

from test_chrome_bookmark_sync import EXTENSION
from test_chrome_history_sync import run_background

SHEETS = "https://docs.google.com/spreadsheets/"
ALLOWED = {"nextInputExclusionURLs": [SHEETS]}
UNFOCUSED = {"type": "activePage", "focused": False}


def page(number, excluded=False):
    return {"type": "activePage", "focused": True, "page": number, "excluded": excluded}


def reports(result, port=0):
    return result["ports"][port]["posted"]


def run_matching(calls):
    """Runs page-exclusion.js alone and returns what each call gives"""
    script = """
const fs = require("fs")
const vm = require("vm")
const [path, calls] = JSON.parse(process.argv[process.argv.length - 1])
const sandbox = { URL }
vm.createContext(sandbox)
vm.runInContext(fs.readFileSync(path, "utf8"), sandbox)
const results = calls.map(([name, ...args]) => vm.runInContext(name, sandbox)(...args))
process.stdout.write(JSON.stringify(results))
"""
    completed = subprocess.run(
        ["node", "-e", script, json.dumps([str(EXTENSION / "page-exclusion.js"), calls])],
        check=True, capture_output=True, text=True,
    )
    return json.loads(completed.stdout)


class PageExclusionMatchingTests(unittest.TestCase):
    """The extension compares the page with the list as myim used to"""

    def address(self, *texts):
        return run_matching([["exclusionAddress", text] for text in texts])

    def excluded(self, registered, *pages):
        return run_matching([["isExcludedPage", registered, page] for page in pages])

    def test_the_query_and_fragment_are_left_out(self):
        self.assertEqual(self.address(
            "https://docs.google.com/spreadsheets/d/abc123/edit?gid=0#gid=0",
            "HTTPS://Docs.Google.COM/spreadsheets/",
            "https://example.com",
            "https://user:secret@example.com/a",
            "https://example.com:443/a",
            "http://example.com:8080/a",
            "  https://example.com/a  ",
            "http://[::1]:8080/",
        ), [
            "https://docs.google.com/spreadsheets/d/abc123/edit",
            "https://docs.google.com/spreadsheets/",
            "https://example.com/",
            "https://example.com/a",
            "https://example.com/a",
            "http://example.com:8080/a",
            "https://example.com/a",
            "http://[::1]:8080/",
        ])

    def test_only_http_and_https_addresses_are_taken(self):
        texts = [
            "", "docs.google.com/spreadsheets/", "ftp://example.com/",
            "chrome://settings", "about:blank", "file:///Users/a",
            "javascript:alert(1)", "https://", "https://exa mple.com/",
            "https://example.com:70000/", "https://example.com/a\nb",
            "https://" + "a" * 5000, None, 5,
        ]
        self.assertEqual(self.address(*texts), [None] * len(texts))

    def test_all_spreadsheets_or_one_of_them(self):
        self.assertEqual(self.excluded([SHEETS],
            "https://docs.google.com/spreadsheets/d/abc123/edit#gid=0",
            "https://docs.google.com/spreadsheets/u/0/",
            "https://docs.google.com/spreadsheets",
            "https://docs.google.com/document/d/abc123/edit",
        ), [True, True, True, False])
        self.assertEqual(self.excluded(["https://docs.google.com/spreadsheets/d/abc123/"],
            "https://docs.google.com/spreadsheets/d/abc123/edit?gid=1",
            "https://docs.google.com/spreadsheets/d/abc1234/edit",
            "https://docs.google.com/spreadsheets/d/xyz/edit",
        ), [True, False, False])

    def test_a_path_ends_only_at_a_slash(self):
        self.assertEqual(self.excluded(["https://example.com/app"],
            "https://example.com/app", "https://example.com/app/sheet",
            "https://example.com/application", "https://example.com/ap",
            "https://example.com/App",
        ), [True, True, False, False, False])

    def test_other_hosts_schemes_and_ports_are_not_covered(self):
        self.assertEqual(self.excluded([SHEETS],
            "https://docs.google.com.evil.example/spreadsheets/",
            "https://evil.example/docs.google.com/spreadsheets/",
            "https://sub.docs.google.com/spreadsheets/",
            "http://docs.google.com/spreadsheets/",
            "https://docs.google.com:8443/spreadsheets/",
            "https://evil.example/?u=https://docs.google.com/spreadsheets/",
            "chrome://newtab/",
            None,
        ), [False] * 8)

    def test_a_whole_site_is_covered_by_its_root(self):
        self.assertEqual(self.excluded(["https://example.com/"],
            "https://example.com/", "https://example.com/a/b", "https://www.example.com/",
        ), [True, True, False])

    def test_the_list_keeps_valid_addresses_once(self):
        self.assertEqual(run_matching([
            ["exclusionList", ["not a url", "https://a.example/x?q", "https://a.example/x", "https://b.example"]],
            ["exclusionList", None],
            ["isExcludedPage", [], "https://a.example/"],
        ]), [["https://a.example/x", "https://b.example/"], [], False])


class ActivePageReportTests(unittest.TestCase):
    """The extension tells myim about the page in front only while some
    address is listed and the tab permission is granted, and never the
    address itself"""

    def test_tabs_is_an_optional_permission_apart_from_the_history(self):
        manifest = json.loads((EXTENSION / "manifest.json").read_text())
        self.assertIn("tabs", manifest["optional_permissions"])
        self.assertNotIn("tabs", manifest["permissions"])
        self.assertNotIn("host_permissions", manifest)
        self.assertNotIn("content_scripts", manifest)
        self.assertNotIn("externally_connectable", manifest)

    def test_nothing_is_sent_without_a_list_or_the_permission(self):
        steps = [{"event": "startup"}, {"event": "tabActivated"}, {"event": "focusChanged", "args": [1]}]
        for kwargs in (
            {"tabs_granted": False, "storage": ALLOWED},
            {"tabs_granted": True, "storage": {}},
            {"tabs_granted": True, "storage": {"nextInputExclusionURLs": []}},
            # The option that turned it on before the list
            {"tabs_granted": True, "storage": {"activePageEnabled": True}},
        ):
            result = run_background(steps, **kwargs)
            self.assertEqual(result["ports"], [], kwargs)
            # Bookmarks still sync
            self.assertIn("replaceBookmarks", [m["type"] for m in result["sent"]])

    def test_no_address_leaves_the_browser(self):
        result = run_background([
            {"event": "startup"},
            {"tabState": {"tabs": {1: {"url": "https://docs.google.com/spreadsheets/d/a/edit?gid=0", "active": True}}}},
            {"event": "tabActivated"},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1), page(2, True)])
        posted = json.dumps(result["ports"])
        for part in ("a.example", "docs.google", "spreadsheets", "http"):
            self.assertNotIn(part, posted)

    def test_tabs_windows_and_pages_are_followed(self):
        result = run_background([
            {"tabState": {"tabs": {1: {"url": "https://docs.google.com/spreadsheets/d/a/edit#gid=0", "active": True}}}},
            {"event": "tabActivated", "args": [{"tabId": 2, "windowId": 1}]},
            {"tabState": {"tabs": {1: {"url": "chrome://newtab/", "active": True}}}},
            {"event": "tabUpdated", "args": [2, {"url": "chrome://newtab/"}, {"active": True}]},
            {"tabState": {"focusedWindow": {"id": 1, "focused": False}}},
            {"event": "focusChanged", "args": [-1]},
            {"tabState": {"focusedWindow": {"id": 3, "focused": True},
                          "tabs": {3: {"url": "http://localhost:8080/app?x", "active": True}}}},
            {"event": "focusChanged", "args": [3]},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [
            page(1), page(2, True), page(3), UNFOCUSED, page(4),
        ])

    def test_the_same_page_keeps_its_number_after_the_focus_comes_back(self):
        result = run_background([
            {"tabState": {"focusedWindow": {"id": 1, "focused": False}}},
            {"event": "focusChanged", "args": [-1]},
            {"tabState": {"focusedWindow": {"id": 1, "focused": True}}},
            {"event": "focusChanged", "args": [1]},
            {"tabState": {"tabs": {1: {"url": "https://a.example/x?other", "active": True}}}},
            {"event": "tabUpdated", "args": [2, {"url": "https://a.example/x?other"}, {"active": True}]},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1), UNFOCUSED, page(1)])

    def test_a_background_tab_changes_nothing_and_the_same_page_is_told_once(self):
        result = run_background([
            {"tabState": {"tabs": {1: {"url": "https://b.example/", "active": True}}}},
            {"event": "tabUpdated", "args": [5, {"url": "https://b.example/"}, {"active": False}]},
            {"event": "tabUpdated", "args": [5, {"title": "x"}, {"active": True}]},
            {"tabState": {"tabs": {1: {"url": "https://a.example/x", "active": True}}}},
            {"event": "tabActivated"},
            {"event": "focusChanged", "args": [1]},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1)])

    def test_a_late_answer_does_not_replace_a_newer_one(self):
        result = run_background([
            {"tabState": {"tabs": {1: {"url": "https://b.example/", "active": True}},
                          "delays": [150]}},
            # Asked while focused, answered after the focus left
            {"event": "tabActivated"},
            {"tabState": {"focusedWindow": {"id": 1, "focused": False}}},
            {"event": "focusChanged", "args": [-1]},
            {"settle": 300},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1), UNFOCUSED])

    def test_a_closed_host_is_connected_again_with_the_current_page(self):
        result = run_background([
            {"hostClosed": 0},
            {"tabState": {"tabs": {1: {"url": "https://c.example/p", "active": True}}}},
            {"flush": True},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(len(result["ports"]), 2)
        self.assertEqual(reports(result, 1), [page(2)])

    def test_a_changed_list_is_followed_at_once(self):
        result = run_background([
            {"storage": {"nextInputExclusionURLs": [SHEETS, "https://a.example/"]}},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1), page(1, True)])

    def test_emptying_the_list_closes_the_connection(self):
        result = run_background([
            {"storage": {"nextInputExclusionURLs": []}},
            {"event": "tabActivated"},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(len(result["ports"]), 1)
        self.assertTrue(result["ports"][0]["disconnected"])

    def test_granting_it_later_starts_telling(self):
        result = run_background([
            {"event": "tabActivated"},
            {"grantTabs": True},
            {"event": "permissionAdded", "args": [{"permissions": ["tabs"]}]},
        ], tabs_granted=False, storage=ALLOWED)
        self.assertEqual(reports(result), [page(1)])

    def test_a_missing_host_leaves_the_bookmarks_alone(self):
        result = run_background(
            [{"event": "startup"}, {"event": "tabActivated"}],
            tabs_granted=True, storage=ALLOWED, connect_fails=True,
        )
        self.assertEqual(result["ports"], [])
        self.assertIn("replaceBookmarks", [m["type"] for m in result["sent"]])

    def test_the_old_option_is_removed_with_its_permission_when_nothing_is_listed(self):
        result = run_background([{"event": "installed"}], enabled=False,
                                tabs_granted=True, storage={"activePageEnabled": True})
        self.assertNotIn("activePageEnabled", result["storage"])
        self.assertEqual(result["permissionsRemoved"], ["tabs"])
        self.assertEqual(result["ports"], [])

    def test_a_listed_address_keeps_the_permission(self):
        result = run_background([{"event": "installed"}], enabled=False, tabs_granted=True,
                                storage=dict(ALLOWED, activePageEnabled=True))
        self.assertNotIn("activePageEnabled", result["storage"])
        self.assertEqual(result["permissionsRemoved"], [])
        self.assertEqual(reports(result), [page(1)])

    def test_saving_the_list_asks_for_the_permission_in_the_click(self):
        script = (EXTENSION / "options.js").read_text()
        self.assertIn('permissions: ["tabs"]', script)
        handler = script[script.index('getElementById("saveExclusions")'):]
        # Nothing is awaited before the request, so the click still counts
        self.assertLess(handler.index("extensionAPI.permissions.request(ACTIVE_PAGE_PERMISSION)"),
                        handler.index("await extensionAPI.storage"))
        self.assertNotIn("await", handler[:handler.index("await extensionAPI.permissions.request")]
                         .replace("async () =>", ""))
        self.assertIn("extensionAPI.permissions.remove(ACTIVE_PAGE_PERMISSION)", handler)
        self.assertNotIn("activePageEnabled", script)
        self.assertIn('id="exclusionURLs"', (EXTENSION / "options.html").read_text())


if __name__ == "__main__":
    unittest.main()


class ActivePageHostTests(unittest.TestCase):
    """The host passes reports on to myim's socket and answers nothing"""

    @classmethod
    def setUpClass(cls):
        from test_chrome_bookmark_sync import built_host
        cls.host = built_host()

    def test_only_checked_reports_reach_the_socket(self):
        import os
        import shutil
        import socket
        import struct
        import subprocess
        import tempfile
        import threading

        if self.host is None:
            self.skipTest("the host does not build")
        # A short folder, as socket paths are limited in length
        home = tempfile.mkdtemp(prefix="myimap", dir="/tmp")
        self.addCleanup(shutil.rmtree, home, True)
        run = os.path.join(home, "Library", "Application Support", "myim", "run")
        os.makedirs(run)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(os.path.join(run, "active-page.sock"))
        server.listen(1)
        server.settimeout(10)
        received = []

        def accept():
            connection, _ = server.accept()
            data = b""
            connection.settimeout(10)
            while True:
                chunk = connection.recv(4096)
                if not chunk:
                    break
                data += chunk
            while data:
                (length,) = struct.unpack("<I", data[:4])
                received.append(json.loads(data[4:4 + length]))
                data = data[4 + length:]

        thread = threading.Thread(target=accept)
        thread.start()

        def frame(message):
            payload = json.dumps(message).encode()
            return struct.pack("<I", len(payload)) + payload

        messages = [
            {"type": "activePage", "focused": True, "page": 1, "excluded": True},
            {"type": "activePage", "focused": "yes", "page": 2, "excluded": False},
            # An address, as earlier versions sent, is not passed on
            {"type": "activePage", "focused": True, "url": "https://a.example/"},
            {"type": "activePage", "focused": True, "page": 3, "excluded": False,
             "url": "https://a.example/"},
            {"type": "activePage", "focused": False},
        ]
        completed = subprocess.run(
            [str(self.host)],
            input=b"".join(frame(m) for m in messages),
            capture_output=True,
            env=dict(os.environ, MYIM_ACTIVE_PAGE_SOCKET=os.path.join(run, "active-page.sock")),
            timeout=30,
        )
        thread.join(15)
        server.close()
        self.assertEqual(completed.returncode, 0)
        # Nothing is answered to the browser
        self.assertEqual(completed.stdout, b"")
        self.assertEqual(received, [
            {"type": "activePage", "focused": True, "page": 1, "excluded": True},
            {"type": "activePage", "focused": False},
        ])


class NextInputPageGateTests(unittest.TestCase):
    """Every way an offer is made or learned asks about the page first"""

    @classmethod
    def setUpClass(cls):
        root = EXTENSION.parent.parent
        cls.source = (root / "Sources/MyIMEMacOS/InputController.swift").read_text()

    def body(self, signature):
        start = self.source.index(signature)
        end = self.source.index("\n    private func ", start + len(signature))
        return self.source[start:end]

    def test_a_commit_is_neither_offered_nor_learned_on_an_excluded_page(self):
        body = self.body("private func recordCommittedInput(")
        self.assertIn("let pageAvailability = followActivePage().availability", body)
        gate = body.index("guard pageAvailability == .available else")
        self.assertLess(gate, body.index("learnedCandidateModels("))
        self.assertLess(gate, body.index("beginCandidates("))
        self.assertIn("self.isStillOnPage(pageState)", body)

    def test_a_paste_and_the_conversion_context_ask_too(self):
        self.assertIn("followActivePage().availability == .available",
                      self.body("private func followPastedText("))
        self.assertIn("&& followActivePage().availability == .available\n            ? nextInputCandidateCoordinator",
                      self.source)

    def test_shown_offers_take_no_key_after_the_page_changed(self):
        body = self.body("override func handle(")
        self.assertLess(body.index("followActivePageChange()"), body.index("handleUnmeasured("))
        change = self.body("private func followActivePageChange(")
        self.assertIn("dismissNextInputCandidates(clearMarkedTextIn: client())", change)


class ActivePageHostReconnectTests(unittest.TestCase):
    """myim that starts again hears the page without waiting for a change"""

    @classmethod
    def setUpClass(cls):
        from test_chrome_bookmark_sync import built_host
        cls.host = built_host()

    def test_the_last_report_is_told_again_after_myim_restarts(self):
        import os
        import shutil
        import socket
        import struct
        import subprocess
        import tempfile

        if self.host is None:
            self.skipTest("the host does not build")
        folder = tempfile.mkdtemp(prefix="myimrc", dir="/tmp")
        self.addCleanup(shutil.rmtree, folder, True)
        path = os.path.join(folder, "active-page.sock")

        def listen():
            server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            server.bind(path)
            server.listen(1)
            server.settimeout(10)
            return server

        def read_one(connection):
            connection.settimeout(10)
            header = connection.recv(4)
            (length,) = struct.unpack("<I", header)
            data = b""
            while len(data) < length:
                data += connection.recv(length - len(data))
            return json.loads(data)

        server = listen()
        told = {"type": "activePage", "focused": True, "page": 4, "excluded": True}
        payload = json.dumps(told).encode()
        process = subprocess.Popen(
            [str(self.host)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            env=dict(os.environ, MYIM_ACTIVE_PAGE_SOCKET=path),
        )
        self.addCleanup(process.kill)
        process.stdin.write(struct.pack("<I", len(payload)) + payload)
        process.stdin.flush()
        first, _ = server.accept()
        self.assertEqual(read_one(first), told)
        # myim quits and starts again
        first.close()
        server.close()
        os.unlink(path)
        server = listen()
        second, _ = server.accept()
        self.assertEqual(read_one(second), told)
        process.stdin.close()
        self.assertEqual(process.wait(10), 0)
        second.close()
        server.close()
