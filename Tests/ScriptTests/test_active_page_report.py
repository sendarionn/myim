import json
import unittest

from test_chrome_bookmark_sync import EXTENSION
from test_chrome_history_sync import run_background

ALLOWED = {"activePageEnabled": True}


def page(focused, url):
    return {"type": "activePage", "focused": focused, "url": url}


def reports(result, port=0):
    return result["ports"][port]["posted"]


class ActivePageReportTests(unittest.TestCase):
    """The extension tells myim the page in front only while allowed"""

    def test_tabs_is_an_optional_permission_apart_from_the_history(self):
        for name in ("manifest.json", "manifest.firefox.json"):
            manifest = json.loads((EXTENSION / name).read_text())
            self.assertIn("tabs", manifest["optional_permissions"])
            self.assertNotIn("tabs", manifest["permissions"])
            self.assertNotIn("host_permissions", manifest)
            self.assertNotIn("content_scripts", manifest)
            self.assertNotIn("externally_connectable", manifest)

    def test_nothing_is_sent_without_the_option_or_the_permission(self):
        steps = [{"event": "startup"}, {"event": "tabActivated"}, {"event": "focusChanged", "args": [1]}]
        for kwargs in (
            {"tabs_granted": False, "storage": ALLOWED},
            {"tabs_granted": True, "storage": {}},
        ):
            result = run_background(steps, **kwargs)
            self.assertEqual(result["ports"], [], kwargs)
            # Bookmarks still sync
            self.assertIn("replaceBookmarks", [m["type"] for m in result["sent"]])

    def test_the_address_goes_without_its_query_and_fragment(self):
        result = run_background([{"event": "startup"}], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(len(result["ports"]), 1)
        self.assertEqual(reports(result), [page(True, "https://a.example/x")])
        self.assertNotIn("q=1", json.dumps(result["ports"]))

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
            page(True, "https://a.example/x"),
            page(True, "https://docs.google.com/spreadsheets/d/a/edit"),
            page(True, None),
            page(False, None),
            page(True, "http://localhost:8080/app"),
        ])

    def test_a_background_tab_changes_nothing_and_the_same_page_is_told_once(self):
        result = run_background([
            {"tabState": {"tabs": {1: {"url": "https://b.example/", "active": True}}}},
            {"event": "tabUpdated", "args": [5, {"url": "https://b.example/"}, {"active": False}]},
            {"event": "tabUpdated", "args": [5, {"title": "x"}, {"active": True}]},
            {"tabState": {"tabs": {1: {"url": "https://a.example/x", "active": True}}}},
            {"event": "tabActivated"},
            {"event": "focusChanged", "args": [1]},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(reports(result), [page(True, "https://a.example/x")])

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
        self.assertEqual(reports(result), [page(True, "https://a.example/x"), page(False, None)])

    def test_a_closed_host_is_connected_again_with_the_current_page(self):
        result = run_background([
            {"hostClosed": 0},
            {"tabState": {"tabs": {1: {"url": "https://c.example/p", "active": True}}}},
            {"flush": True},
        ], tabs_granted=True, storage=ALLOWED)
        self.assertEqual(len(result["ports"]), 2)
        self.assertEqual(reports(result, 1), [page(True, "https://c.example/p")])

    def test_turning_it_off_closes_the_connection(self):
        result = run_background([
            {"storage": {"activePageEnabled": False}},
            {"grantTabs": False},
            {"message": {"type": "activePageChanged"}},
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
        self.assertEqual(reports(result), [page(True, "https://a.example/x")])

    def test_firefox_tells_the_same_way(self):
        result = run_background(
            [{"event": "tabActivated"}],
            tabs_granted=True, storage=ALLOWED, firefox=True,
        )
        self.assertEqual(reports(result), [page(True, "https://a.example/x")])

    def test_a_missing_host_leaves_the_bookmarks_alone(self):
        result = run_background(
            [{"event": "startup"}, {"event": "tabActivated"}],
            tabs_granted=True, storage=ALLOWED, connect_fails=True,
        )
        self.assertEqual(result["ports"], [])
        self.assertIn("replaceBookmarks", [m["type"] for m in result["sent"]])

    def test_the_option_asks_for_the_permission_in_the_click(self):
        script = (EXTENSION / "options.js").read_text()
        self.assertIn('permissions: ["tabs"]', script)
        self.assertIn("extensionAPI.permissions.request(ACTIVE_PAGE_PERMISSION)", script)
        self.assertIn("extensionAPI.permissions.remove(ACTIVE_PAGE_PERMISSION)", script)


if __name__ == "__main__":
    unittest.main()


class ActivePageHostTests(unittest.TestCase):
    """The host passes reports on to myim's socket and answers nothing"""

    @classmethod
    def setUpClass(cls):
        from test_chrome_bookmark_sync import built_host
        cls.host = built_host()

    def test_reports_reach_the_socket_without_their_query(self):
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
            {"type": "activePage", "focused": True, "url": "https://docs.google.com/spreadsheets/d/a/edit?gid=0#x"},
            {"type": "activePage", "focused": "yes", "url": None},
            {"type": "activePage", "focused": True, "url": "chrome://newtab/"},
            {"type": "activePage", "focused": False, "url": "https://a.example/"},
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
            {"type": "activePage", "focused": True, "url": "https://docs.google.com/spreadsheets/d/a/edit"},
            {"type": "activePage", "focused": True, "url": None},
            {"type": "activePage", "focused": False, "url": None},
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
        payload = json.dumps({"type": "activePage", "focused": True,
                              "url": "https://docs.google.com/spreadsheets/d/a/edit"}).encode()
        process = subprocess.Popen(
            [str(self.host)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            env=dict(os.environ, MYIM_ACTIVE_PAGE_SOCKET=path),
        )
        self.addCleanup(process.kill)
        process.stdin.write(struct.pack("<I", len(payload)) + payload)
        process.stdin.flush()
        first, _ = server.accept()
        self.assertEqual(read_one(first)["url"], "https://docs.google.com/spreadsheets/d/a/edit")
        # myim quits and starts again
        first.close()
        server.close()
        os.unlink(path)
        server = listen()
        second, _ = server.accept()
        self.assertEqual(read_one(second), {
            "type": "activePage", "focused": True,
            "url": "https://docs.google.com/spreadsheets/d/a/edit",
        })
        process.stdin.close()
        self.assertEqual(process.wait(10), 0)
        second.close()
        server.close()
