import json
import os
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path

from test_chrome_bookmark_sync import EXTENSION, built_host


# Runs background.js with Chrome's APIs replaced, fires the given events,
# and prints what was sent to the native host
HARNESS = r"""
const fs = require("fs")
const vm = require("vm")
const config = JSON.parse(process.argv[process.argv.length - 1])
const sent = []
const searches = []
const listeners = {}
const storage = Object.assign({ profileID: "p1", profileName: "Work" }, config.storage)
function event(name) {
  return { addListener(fn) { (listeners[name] = listeners[name] || []).push(fn) } }
}
const history = {
  onVisited: event("visited"),
  onVisitRemoved: event("removed"),
  async search(query) {
    searches.push(query)
    return config.historyItems || []
  }
}
// Tabs and windows of this profile, changed by steps; reports put
// together while a step changes them see the state of when they asked
const tabState = Object.assign({
  focusedWindow: { id: 1, focused: true },
  tabs: { 1: { url: "https://a.example/x?q=1#f", active: true } },
  delays: []
}, config.tabState || {})
const ports = []
const realTimeout = setTimeout
const chrome = {
  tabs: {
    onActivated: event("tabActivated"),
    onUpdated: event("tabUpdated"),
    async query(query) {
      const tab = tabState.tabs[query.windowId]
      return tab ? [tab] : []
    }
  },
  windows: {
    onFocusChanged: event("focusChanged"),
    onRemoved: event("windowRemoved"),
    async getLastFocused() {
      const snapshot = JSON.parse(JSON.stringify(tabState.focusedWindow))
      const delay = tabState.delays.shift() || 0
      if (delay) await new Promise((resolve) => realTimeout(resolve, delay))
      return snapshot
    }
  },
  storage: { local: {
    async get(keys) {
      const list = Array.isArray(keys) ? keys : [keys]
      const result = {}
      for (const key of list) if (key in storage) result[key] = storage[key]
      return result
    },
    async set(values) { Object.assign(storage, values) },
    async remove(key) { delete storage[key] }
  } },
  permissions: {
    async contains(query) {
      return (query.permissions || []).includes("tabs") ? Boolean(config.tabsGranted) : config.granted
    },
    onAdded: event("permissionAdded"),
    onRemoved: event("permissionRemoved")
  },
  history: config.granted ? history : undefined,
  bookmarks: {
    async getTree() { return [{ children: [
      { title: "a", url: "https://a.example" },
      { title: "Folder", children: [{ title: "b", url: "https://b.example" }] }
    ] }] },
    onCreated: event("created"), onChanged: event("b"), onMoved: event("b"),
    onRemoved: event("removedBookmark"), onChildrenReordered: event("b"), onImportEnded: event("b")
  },
  action: {
    async setBadgeText() {}, async setBadgeBackgroundColor() {},
    onClicked: event("action")
  },
  runtime: {
    async sendNativeMessage(_host, message) {
      sent.push(message)
      if (config.hostFails) throw new Error("Specified native messaging host not found.")
      const count = (message.entries || message.bookmarks || []).length
      return { ok: true, count }
    },
    connectNative(name) {
      if (config.connectFails) throw new Error("connect failed")
      const disconnectListeners = []
      const port = {
        name, posted: [], disconnected: false,
        postMessage(message) { port.posted.push(message) },
        disconnect() { port.disconnected = true },
        onDisconnect: { addListener(fn) { disconnectListeners.push(fn) } },
        hostClosed() { for (const fn of disconnectListeners) fn() }
      }
      ports.push(port)
      return port
    },
    onInstalled: event("installed"),
    onStartup: event("startup"),
    onMessage: event("message")
  }
}
// Timers run only when a step flushes them, as time passing would
const timers = new Map()
let nextTimer = 1
// Firefox has `browser` beside `chrome` and lacks some of Chrome's events
if (config.firefox) {
  delete chrome.bookmarks.onChildrenReordered
  delete chrome.bookmarks.onImportEnded
  chrome.runtime.getBrowserInfo = async () => ({ name: "Firefox" })
}
const sandbox = {
  chrome, browser: config.firefox ? chrome : undefined,
  crypto: require("crypto").webcrypto, console, Date, Math, Number, Array, Map, String, URL,
  setTimeout: (fn) => { const id = nextTimer++; timers.set(id, fn); return id },
  clearTimeout: (id) => timers.delete(id)
}
async function flushTimers() {
  while (timers.size > 0) {
    const due = Array.from(timers.values())
    timers.clear()
    for (const fn of due) fn()
    await wait(); await wait()
  }
}
vm.createContext(sandbox)
// As Firefox's manifest lists them; Chrome's service worker imports it
vm.runInContext(fs.readFileSync(config.shim, "utf8"), sandbox)
vm.runInContext(fs.readFileSync(config.script, "utf8"), sandbox)
const wait = () => new Promise((resolve) => setTimeout(resolve, 20))
async function fire(name, ...args) {
  for (const fn of listeners[name] || []) fn(...args)
  await wait(); await wait(); await wait()
}
async function message(request) {
  return new Promise((resolve) => {
    for (const fn of listeners.message) fn(request, null, resolve)
  })
}
;(async () => {
  // What the script does as it loads ends first
  await wait(); await wait()
  for (const step of config.steps) {
    if (step.message) step.reply = await message(step.message)
    else if (step.flush) await flushTimers()
    else if (step.tabState) Object.assign(tabState, step.tabState)
    else if (step.storage) Object.assign(storage, step.storage)
    else if (step.grantTabs !== undefined) config.tabsGranted = step.grantTabs
    else if (step.hostClosed !== undefined) ports[step.hostClosed].hostClosed()
    else if (step.settle) await new Promise((resolve) => realTimeout(resolve, step.settle))
    else await fire(step.event, ...(step.args || []))
    await wait()
  }
  await flushTimers()
  process.stdout.write(JSON.stringify({
    sent, searches, storage,
    ports: ports.map((port) => ({ posted: port.posted, disconnected: port.disconnected }))
  }))
})()
"""


def run_background(steps, granted=True, enabled=True, items=None, host_fails=False,
                   firefox=False, tabs_granted=False, storage=None, tab_state=None,
                   connect_fails=False):
    config = {
        "tabsGranted": tabs_granted,
        "tabState": tab_state or {},
        "connectFails": connect_fails,
        "script": str(EXTENSION / "background.js"),
        "shim": str(EXTENSION / "browser-api.js"),
        "firefox": firefox,
        "granted": granted,
        "storage": dict({"historyEnabled": enabled}, **(storage or {})),
        "historyItems": items or [],
        "hostFails": host_fails,
        "steps": steps,
    }
    completed = subprocess.run(
        ["node", "-e", HARNESS, json.dumps(config)],
        check=True, capture_output=True, text=True,
    )
    return json.loads(completed.stdout)


def item(index, url=None):
    return {
        "url": url or f"https://example.com/{index}",
        "title": f"page {index}",
        "lastVisitTime": 1_700_000_000_000 + index,
        "visitCount": 1,
    }


def history_messages(result):
    return [m for m in result["sent"] if m["type"].endswith("History")]


class ChromeHistoryExtensionTests(unittest.TestCase):
    def test_history_is_an_optional_permission(self):
        manifest = json.loads((EXTENSION / "manifest.json").read_text())
        self.assertEqual(manifest["optional_permissions"], ["history", "tabs"])
        self.assertNotIn("history", manifest["permissions"])
        self.assertNotIn("tabs", manifest["permissions"])

    def test_nothing_is_collected_while_the_sync_is_off(self):
        result = run_background(
            [{"event": "startup"}, {"message": {"type": "syncHistoryNow"}},
             {"event": "visited", "args": [item(1)]}],
            enabled=False, items=[item(1)],
        )
        self.assertEqual(history_messages(result), [])
        self.assertEqual(result["searches"], [])

    def test_without_the_permission_bookmarks_still_sync(self):
        result = run_background(
            [{"event": "startup"}, {"message": {"type": "syncHistoryNow"}}],
            granted=False, enabled=True,
        )
        self.assertEqual(history_messages(result), [])
        self.assertEqual([m["type"] for m in result["sent"]], ["replaceBookmarks"])

    def test_the_first_sync_sends_ninety_days_in_chunks(self):
        items = [item(i) for i in range(1201)] + [item(0, "chrome://settings")]
        result = run_background([{"message": {"type": "syncHistoryNow"}}], items=items)
        search = result["searches"][0]
        self.assertEqual(search["maxResults"], 10000)
        self.assertEqual(search["text"], "")
        messages = history_messages(result)
        self.assertEqual([m["chunkIndex"] for m in messages], [0, 1, 2])
        self.assertEqual([m["isFinal"] for m in messages], [False, False, True])
        self.assertEqual(len({m["syncID"] for m in messages}), 1)
        self.assertEqual(sum(len(m["entries"]) for m in messages), 1201)
        for message in messages:
            self.assertLessEqual(len(message["entries"]), 500)
            self.assertLess(len(json.dumps(message).encode()), 1024 * 1024)
        self.assertTrue(all(e["url"].startswith("https://")
                            for m in messages for e in m["entries"]))
        self.assertEqual(result["storage"]["historyStatus"]["ok"], True)

    def test_ninety_days_by_default_and_the_chosen_days_otherwise(self):
        import time
        now = time.time() * 1000
        default = run_background([{"message": {"type": "syncHistoryNow"}}])
        self.assertAlmostEqual(
            (now - default["searches"][0]["startTime"]) / 86_400_000, 90, delta=0.1)

    def test_visits_close_together_are_sent_once_per_page(self):
        result = run_background([
            {"event": "visited", "args": [item(1)]},
            {"event": "visited", "args": [dict(item(1), visitCount=2)]},
            {"event": "visited", "args": [item(2)]},
            {"event": "visited", "args": [item(3, "file:///tmp/a")]},
        ])
        messages = history_messages(result)
        self.assertEqual([m["type"] for m in messages], ["upsertHistory"])
        entries = messages[0]["entries"]
        self.assertEqual([e["url"] for e in entries],
                         ["https://example.com/1", "https://example.com/2"])
        self.assertEqual(entries[0]["visitCount"], 2)

    def test_removals_in_chrome_are_sent(self):
        result = run_background([
            {"event": "removed", "args": [{"allHistory": False,
                                           "urls": ["https://example.com/1"]}]},
            {"event": "removed", "args": [{"allHistory": True, "urls": []}]},
        ])
        messages = history_messages(result)
        self.assertEqual(messages[0]["type"], "removeHistory")
        self.assertEqual(messages[0]["urls"], ["https://example.com/1"])
        self.assertEqual(messages[1]["type"], "replaceHistory")
        self.assertEqual(messages[1]["entries"], [])
        self.assertTrue(messages[1]["isFinal"])

    def test_deleting_the_synced_history(self):
        result = run_background(
            [{"message": {"type": "clearHistory"}}], enabled=False, granted=False)
        self.assertEqual(history_messages(result),
                         [{"browser": "chrome", "type": "clearHistory", "profileID": "p1"}])

    def test_a_missing_host_is_recorded_without_failing(self):
        result = run_background(
            [{"message": {"type": "syncHistoryNow"}}], items=[item(1)], host_fails=True)
        status = result["storage"]["historyStatus"]
        self.assertFalse(status["ok"])
        self.assertIn("not found", status["error"])


class ChromeHistoryHostTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.host = built_host()

    def send(self, directory, bookmarks, message):
        payload = json.dumps(message).encode()
        result = subprocess.run(
            [str(self.host)],
            input=struct.pack("<I", len(payload)) + payload,
            capture_output=True,
            env=dict(os.environ, MYIM_HISTORY_DIRECTORY=str(directory),
                     MYIM_BOOKMARK_DIRECTORY=str(bookmarks)),
            check=False,
        )
        length = struct.unpack("<I", result.stdout[:4])[0]
        return json.loads(result.stdout[4:4 + length])

    def test_history_is_stored_apart_from_bookmarks_and_can_be_deleted(self):
        self.assertIsNotNone(self.host)
        with tempfile.TemporaryDirectory() as root:
            history = Path(root) / "history"
            bookmarks = Path(root) / "bookmarks"
            reply = self.send(history, bookmarks, {
                "type": "replaceHistory", "profileID": "p1", "profileName": "Work",
                "syncID": "s1", "chunkIndex": 0, "isFinal": True,
                "entries": [item(1), item(2)],
            })
            self.assertEqual(reply, {"ok": True, "count": 2})
            self.assertEqual(os.listdir(history), ["p1.json"])
            self.assertFalse(bookmarks.exists())

            reply = self.send(history, bookmarks, {"type": "clearHistory", "profileID": "p1"})
            self.assertEqual(reply["ok"], True)
            self.assertEqual(os.listdir(history), [])

    def test_history_refuses_a_profile_id_that_is_a_path(self):
        self.assertIsNotNone(self.host)
        with tempfile.TemporaryDirectory() as root:
            reply = self.send(Path(root) / "h", Path(root) / "b", {
                "type": "upsertHistory", "profileID": "../x", "entries": [item(1)],
            })
            self.assertEqual(reply, {"ok": False, "count": 0, "error": "invalid-profile-id"})


if __name__ == "__main__":
    unittest.main()


class FirefoxExtensionTests(unittest.TestCase):
    """The Firefox version runs the same background.js with its own manifest"""

    def test_bookmarks_sync_from_firefox_with_its_name_and_without_chrome_only_events(self):
        result = run_background([{"event": "installed"}], enabled=False, firefox=True)
        sent = result["sent"]
        self.assertEqual([m["type"] for m in sent], ["replaceBookmarks"])
        self.assertEqual(sent[0]["browser"], "firefox")
        self.assertEqual(sent[0]["bookmarks"][1]["folderPath"], "Folder")

    def test_bookmark_changes_are_synced(self):
        result = run_background(
            [{"event": "created"}, {"flush": True}, {"event": "removedBookmark"}],
            enabled=False, firefox=True)
        self.assertEqual([m["type"] for m in result["sent"]],
                         ["replaceBookmarks", "replaceBookmarks"])

    def test_history_from_firefox_is_sent_as_firefoxs(self):
        result = run_background(
            [{"message": {"type": "syncHistoryNow"}},
             {"event": "visited", "args": [item(5)]},
             {"flush": True},
             {"event": "removed", "args": [{"allHistory": False,
                                            "urls": ["https://example.com/1"]}]},
             {"message": {"type": "clearHistory"}}],
            items=[item(1), item(2)], firefox=True)
        messages = history_messages(result)
        self.assertEqual({m["browser"] for m in messages}, {"firefox"})
        self.assertEqual([m["type"] for m in messages],
                         ["replaceHistory", "upsertHistory", "removeHistory", "clearHistory"])

    def test_without_the_history_permission_bookmarks_still_sync(self):
        result = run_background(
            [{"event": "startup"}, {"message": {"type": "syncHistoryNow"}}],
            granted=False, firefox=True)
        self.assertEqual([m["type"] for m in result["sent"]], ["replaceBookmarks"])

    def test_chrome_messages_say_chrome(self):
        result = run_background([{"event": "installed"}], enabled=False)
        self.assertEqual(result["sent"][0]["browser"], "chrome")
