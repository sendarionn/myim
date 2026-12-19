// Sends this browser profile's bookmarks, and its browsing history once
// the user turns that on in the options, to myim through native messaging.
// Both go only to the myim host on this Mac.

// The service worker loads what it shares with the options page
if (typeof extensionAPI === "undefined" && typeof importScripts === "function") {
  importScripts("browser-api.js", "page-exclusion.js")
}

const HOST_NAME = "io.github.sendarionn.myim.bookmarks"
const SYNC_DELAY_MS = 1000
const HISTORY_DELAY_MS = 2000
const HISTORY_DEFAULT_DAYS = 90
const HISTORY_MAX_DAYS = 365
const HISTORY_MAX_ENTRIES = 10000
// Each message stays far below native messaging's size limits
const HISTORY_CHUNK_SIZE = 500
let syncTimer = null
let historyTimer = null
const pendingVisits = new Map()
let historyListenersAdded = false
// Visits during a full sync wait for it, so its last chunk does not
// replace them
let isSyncingHistory = false

// One message at a time, so the host never applies them out of order
let nativeQueue = Promise.resolve()
function sendNative(message) {
  const result = nativeQueue.then(() =>
    extensionAPI.runtime.sendNativeMessage(HOST_NAME, message))
  nativeQueue = result.catch(() => {})
  return result
}

async function profileSettings() {
  const stored = await extensionAPI.storage.local.get(["profileID", "profileName"])
  let profileID = stored.profileID
  if (!profileID) {
    profileID = crypto.randomUUID()
    await extensionAPI.storage.local.set({ profileID })
  }
  return { profileID, profileName: stored.profileName || DEFAULT_PROFILE_NAME }
}

function flatten(nodes, folders, result) {
  for (const node of nodes) {
    if (node.url) {
      result.push({
        title: node.title || "",
        url: node.url,
        folderPath: folders.join(" / ")
      })
    } else if (node.children) {
      const next = node.title ? folders.concat(node.title) : folders
      flatten(node.children, next, result)
    }
  }
  return result
}

function errorText(error) {
  return String(error && error.message ? error.message : error)
}

async function recordStatus(status) {
  await extensionAPI.storage.local.set({ lastSync: status })
  await extensionAPI.action.setBadgeText({ text: status.ok ? "" : "!" })
  if (!status.ok) {
    await extensionAPI.action.setBadgeBackgroundColor({ color: "#d93025" })
  }
}

async function syncNow() {
  const { profileID, profileName } = await profileSettings()
  const tree = await extensionAPI.bookmarks.getTree()
  const bookmarks = flatten(tree, [], [])
  const message = {
    type: "replaceBookmarks",
    browser: BROWSER_KIND,
    profileID,
    profileName,
    bookmarks
  }
  try {
    const reply = await sendNative(message)
    const ok = Boolean(reply && reply.ok)
    await recordStatus({
      ok,
      at: new Date().toISOString(),
      count: ok ? reply.count : 0,
      error: ok ? null : (reply && reply.error) || "no-reply"
    })
  } catch (error) {
    // The host is missing, not registered for this extension, or failed
    await recordStatus({
      ok: false,
      at: new Date().toISOString(),
      count: 0,
      error: errorText(error)
    })
  }
}

function scheduleSync() {
  if (syncTimer) clearTimeout(syncTimer)
  syncTimer = setTimeout(() => {
    syncTimer = null
    syncNow()
  }, SYNC_DELAY_MS)
}

// Browsing history

function historyDays(value) {
  const days = Number(value)
  return Number.isInteger(days) && days >= 1 && days <= HISTORY_MAX_DAYS
    ? days
    : HISTORY_DEFAULT_DAYS
}

// Collected only while the user has turned it on and the browser allows it
async function isHistoryActive() {
  const { historyEnabled } = await extensionAPI.storage.local.get("historyEnabled")
  if (historyEnabled !== true || !extensionAPI.history) return false
  return extensionAPI.permissions.contains({ permissions: ["history"] })
}

function isWebPage(url) {
  return /^https?:\/\//i.test(url || "")
}

function historyEntry(item) {
  return {
    url: item.url,
    title: item.title || "",
    lastVisitTime: item.lastVisitTime || 0,
    visitCount: item.visitCount || 0
  }
}

async function recordHistoryStatus(status) {
  await extensionAPI.storage.local.set({ historyStatus: status })
}

async function sendHistory(message) {
  const reply = await sendNative(Object.assign({ browser: BROWSER_KIND }, message))
  if (!reply || !reply.ok) {
    throw new Error((reply && reply.error) || "no-reply")
  }
  return reply
}

// Replaces what myim has with the pages of the chosen days, in chunks
async function syncHistoryNow() {
  if (isSyncingHistory || !(await isHistoryActive())) return
  isSyncingHistory = true
  pendingVisits.clear()
  const { profileID, profileName } = await profileSettings()
  const { historyDays: storedDays } = await extensionAPI.storage.local.get("historyDays")
  const days = historyDays(storedDays)
  try {
    const items = await extensionAPI.history.search({
      text: "",
      startTime: Date.now() - days * 24 * 60 * 60 * 1000,
      maxResults: HISTORY_MAX_ENTRIES
    })
    const entries = items.filter((item) => isWebPage(item.url)).map(historyEntry)
    const syncID = crypto.randomUUID()
    const chunkCount = Math.max(1, Math.ceil(entries.length / HISTORY_CHUNK_SIZE))
    let reply = null
    for (let index = 0; index < chunkCount; index += 1) {
      reply = await sendHistory({
        type: "replaceHistory",
        profileID,
        profileName,
        syncID,
        chunkIndex: index,
        isFinal: index === chunkCount - 1,
        entries: entries.slice(
          index * HISTORY_CHUNK_SIZE,
          (index + 1) * HISTORY_CHUNK_SIZE
        )
      })
    }
    await recordHistoryStatus({
      ok: true,
      at: new Date().toISOString(),
      count: reply.count,
      error: null
    })
  } catch (error) {
    await recordHistoryStatus({
      ok: false,
      at: new Date().toISOString(),
      count: 0,
      error: errorText(error)
    })
  } finally {
    isSyncingHistory = false
  }
}

// Visits close together are sent as one message
async function flushVisits() {
  historyTimer = null
  if (isSyncingHistory) {
    historyTimer = setTimeout(flushVisits, HISTORY_DELAY_MS)
    return
  }
  const entries = Array.from(pendingVisits.values())
  pendingVisits.clear()
  if (entries.length === 0 || !(await isHistoryActive())) return
  const { profileID, profileName } = await profileSettings()
  try {
    let reply = null
    for (let index = 0; index < entries.length; index += HISTORY_CHUNK_SIZE) {
      reply = await sendHistory({
        type: "upsertHistory",
        profileID,
        profileName,
        entries: entries.slice(index, index + HISTORY_CHUNK_SIZE)
      })
    }
    await recordHistoryStatus({
      ok: true,
      at: new Date().toISOString(),
      count: reply.count,
      error: null
    })
  } catch (error) {
    await recordHistoryStatus({
      ok: false,
      at: new Date().toISOString(),
      count: 0,
      error: errorText(error)
    })
  }
}

function handleVisited(item) {
  if (!isWebPage(item.url)) return
  pendingVisits.set(item.url, historyEntry(item))
  if (historyTimer) clearTimeout(historyTimer)
  historyTimer = setTimeout(flushVisits, HISTORY_DELAY_MS)
}

// Pages removed in the browser are removed in myim; clearing all of the
// history leaves an empty list
async function handleVisitRemoved(removed) {
  if (!(await isHistoryActive())) return
  const { profileID, profileName } = await profileSettings()
  try {
    if (removed.allHistory) {
      pendingVisits.clear()
      await sendHistory({
        type: "replaceHistory",
        profileID,
        profileName,
        syncID: crypto.randomUUID(),
        chunkIndex: 0,
        isFinal: true,
        entries: []
      })
    } else {
      const urls = (removed.urls || []).filter(isWebPage)
      for (const url of urls) pendingVisits.delete(url)
      if (urls.length > 0) {
        await sendHistory({ type: "removeHistory", profileID, profileName, urls })
      }
    }
  } catch (error) {
    await recordHistoryStatus({
      ok: false,
      at: new Date().toISOString(),
      count: 0,
      error: errorText(error)
    })
  }
}

async function clearSyncedHistory() {
  pendingVisits.clear()
  const { profileID } = await profileSettings()
  try {
    await sendHistory({ type: "clearHistory", profileID })
    await extensionAPI.storage.local.remove("historyStatus")
    return { ok: true }
  } catch (error) {
    return { ok: false, error: errorText(error) }
  }
}

// extensionAPI.history exists only once the permission is granted
function addHistoryListeners() {
  if (historyListenersAdded || !extensionAPI.history) return
  historyListenersAdded = true
  extensionAPI.history.onVisited.addListener(handleVisited)
  extensionAPI.history.onVisitRemoved.addListener(handleVisitRemoved)
}

// The page in front, for the pages without myim's next input. Only while
// the options list some and the tab permission is granted: the active tab
// of this profile's focused window is compared with the list here, and
// through one open connection the myim host hears only whether it is
// listed, with a number that changes when the page does. The connection
// closing tells myim to forget it

const ACTIVE_PAGE_PERMISSION = { permissions: ["tabs"] }
const ACTIVE_PAGE_RETRY_MS = 5000
let activePagePort = null
let activePageRetryTimer = null
let lastActivePage = null
// Only the newest of the reports being put together is sent
let activePageRequest = 0
// Told apart by their addresses, which stay here
let activePageNumber = 0
let activePageAddress

// The list to compare with, or null when nothing is to be told
async function activePageExclusions() {
  const stored = await extensionAPI.storage.local.get(EXCLUSION_STORAGE_KEY)
  const list = exclusionList(stored[EXCLUSION_STORAGE_KEY])
  if (list.length === 0) return null
  return (await extensionAPI.permissions.contains(ACTIVE_PAGE_PERMISSION)) ? list : null
}

function closeActivePagePort() {
  lastActivePage = null
  if (activePageRetryTimer) {
    clearTimeout(activePageRetryTimer)
    activePageRetryTimer = null
  }
  if (activePagePort) {
    const port = activePagePort
    activePagePort = null
    // Closed here on purpose, so its own disconnection is not reported
    port.disconnect()
  }
}

// Tries again after a while, once, however many failures led here
function scheduleActivePageRetry() {
  if (activePageRetryTimer) return
  activePageRetryTimer = setTimeout(() => {
    activePageRetryTimer = null
    reportActivePage()
  }, ACTIVE_PAGE_RETRY_MS)
}

function activePagePortOrNull() {
  if (activePagePort) return activePagePort
  if (activePageRetryTimer) return null
  try {
    const port = extensionAPI.runtime.connectNative(HOST_NAME)
    port.onDisconnect.addListener(() => {
      // Read before anything else, so the reason is handled here and not
      // left unchecked. The host ends when myim is reinstalled or quits,
      // and a missing host ends the connection at once; both are tried
      // again later
      const error = extensionAPI.runtime.lastError
      // A connection replaced or closed here already is not this one
      if (activePagePort !== port) return
      activePagePort = null
      lastActivePage = null
      if (error) console.info("myim host connection ended:", error.message)
      scheduleActivePageRetry()
    })
    activePagePort = port
    return port
  } catch (error) {
    console.info("myim host connection failed:", errorText(error))
    scheduleActivePageRetry()
    return null
  }
}

async function currentActivePage(list) {
  let window = null
  try {
    window = await extensionAPI.windows.getLastFocused({ windowTypes: ["normal", "popup", "app"] })
  } catch (_error) {
    window = null
  }
  if (!window || !window.focused) return { focused: false }
  const tabs = await extensionAPI.tabs.query({ active: true, windowId: window.id })
  const url = tabs && tabs[0] ? tabs[0].url : null
  return { focused: true, address: exclusionAddress(url), excluded: isExcludedPage(list, url) }
}

async function reportActivePage() {
  const request = ++activePageRequest
  const list = await activePageExclusions()
  if (!list) {
    if (request === activePageRequest) closeActivePagePort()
    return
  }
  let page
  try {
    page = await currentActivePage(list)
  } catch (_error) {
    page = { focused: false }
  }
  // A later event has the newer state
  if (request !== activePageRequest) return
  const port = activePagePortOrNull()
  if (!port) return
  let report = { type: "activePage", focused: false }
  if (page.focused) {
    if (page.address !== activePageAddress) {
      activePageAddress = page.address
      activePageNumber += 1
    }
    report = { type: "activePage", focused: true, page: activePageNumber, excluded: page.excluded }
  }
  if (lastActivePage && lastActivePage.focused === report.focused
      && lastActivePage.page === report.page
      && lastActivePage.excluded === report.excluded) return
  try {
    port.postMessage(report)
    lastActivePage = report
  } catch (_error) {
    // The connection ended under it; the page is told again on the next one
    if (activePagePort === port) {
      activePagePort = null
      lastActivePage = null
      port.disconnect()
    }
    scheduleActivePageRetry()
  }
}

function handleTabUpdated(_tabID, changeInfo, tab) {
  // Background tabs do not change the page in front
  if (tab && tab.active && ("url" in changeInfo || changeInfo.status === "complete")) {
    reportActivePage()
  }
}

function handlePermissionsChanged(permissions) {
  if ((permissions.permissions || []).includes("tabs")) reportActivePage()
}

// The option that once turned the reports on: the list does that now
async function retireActivePageOption() {
  await extensionAPI.storage.local.remove("activePageEnabled")
  if (!(await activePageExclusions())) {
    await extensionAPI.permissions.remove(ACTIVE_PAGE_PERMISSION).catch(() => false)
  }
}

function startUp() {
  scheduleSync()
  reportActivePage()
  // Visits and removals while the browser was closed are caught up by a full sync
  syncHistoryNow()
}

addHistoryListeners()
addListenerIfPresent(extensionAPI.permissions.onAdded, addHistoryListeners)
extensionAPI.runtime.onInstalled.addListener(() => {
  retireActivePageOption().catch(() => {})
  startUp()
})
extensionAPI.runtime.onStartup.addListener(startUp)
extensionAPI.bookmarks.onCreated.addListener(scheduleSync)
extensionAPI.bookmarks.onChanged.addListener(scheduleSync)
extensionAPI.bookmarks.onMoved.addListener(scheduleSync)
extensionAPI.bookmarks.onRemoved.addListener(scheduleSync)
extensionAPI.bookmarks.onChildrenReordered.addListener(scheduleSync)
extensionAPI.bookmarks.onImportEnded.addListener(scheduleSync)
extensionAPI.action.onClicked.addListener(() => extensionAPI.runtime.openOptionsPage())
extensionAPI.tabs.onActivated.addListener(reportActivePage)
extensionAPI.tabs.onUpdated.addListener(handleTabUpdated)
extensionAPI.windows.onFocusChanged.addListener(reportActivePage)
extensionAPI.windows.onRemoved.addListener(reportActivePage)
addListenerIfPresent(extensionAPI.permissions.onAdded, handlePermissionsChanged)
addListenerIfPresent(extensionAPI.permissions.onRemoved, handlePermissionsChanged)
extensionAPI.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && EXCLUSION_STORAGE_KEY in changes) reportActivePage()
})
// The service worker or background page started again tells at once
reportActivePage()

extensionAPI.runtime.onMessage.addListener((request, _sender, sendResponse) => {
  const type = request && request.type
  if (type === "syncNow") {
    syncNow().then(() => sendResponse({ done: true }))
    return true
  }
  if (type === "syncHistoryNow") {
    addHistoryListeners()
    syncHistoryNow().then(() => sendResponse({ done: true }))
    return true
  }
  if (type === "clearHistory") {
    clearSyncedHistory().then(sendResponse)
    return true
  }
  if (type === "activePageChanged") {
    reportActivePage().then(() => sendResponse({ done: true }))
    return true
  }
  return false
})
