const nameField = document.getElementById("profileName")
const statusView = document.getElementById("status")
const historySyncButton = document.getElementById("toggleHistorySync")
const historyDaysField = document.getElementById("historyDays")
const syncHistoryButton = document.getElementById("syncHistory")
const historyStatusView = document.getElementById("historyStatus")
const HISTORY_PERMISSION = { permissions: ["history"] }
const exclusionField = document.getElementById("exclusionURLs")
const activePageStatusView = document.getElementById("activePageStatus")
const ACTIVE_PAGE_PERMISSION = { permissions: ["tabs"] }
// Known before a click, so the permission can be asked for within it
let isHistorySyncing = false

function historyDays(value) {
  const days = Number(value)
  return Number.isInteger(days) && days >= 1 && days <= 365 ? days : 90
}

async function render() {
  const {
    profileName,
    lastSync,
    historyEnabled,
    historyDays: storedDays,
    historyStatus
  } = await extensionAPI.storage.local.get([
    "profileName",
    "lastSync",
    "historyEnabled",
    "historyDays",
    "historyStatus"
  ])
  nameField.value = profileName || DEFAULT_PROFILE_NAME
  if (!lastSync) {
    statusView.textContent = "まだ同期していません"
    statusView.className = "status"
  } else if (lastSync.ok) {
    statusView.textContent =
      `同期済み: ${lastSync.count}件 (${new Date(lastSync.at).toLocaleString()})`
    statusView.className = "status"
  } else {
    statusView.textContent =
      `myimへ接続できません: ${lastSync.error}\n` +
      "myimのブックマーク同期のセットアップを確認してください"
    statusView.className = "status error"
  }

  const granted = await extensionAPI.permissions.contains(HISTORY_PERMISSION)
  const enabled = historyEnabled === true && granted
  isHistorySyncing = enabled
  historySyncButton.textContent = enabled ? "同期を停止" : "同期を開始"
  historySyncButton.disabled = false
  historyDaysField.value = historyDays(storedDays)
  syncHistoryButton.disabled = !enabled
  if (!historyStatus) {
    historyStatusView.textContent = enabled ? "まだ同期していません" : ""
    historyStatusView.className = "status"
  } else if (historyStatus.ok) {
    historyStatusView.textContent =
      `最終同期: ${new Date(historyStatus.at).toLocaleString()}\n` +
      `同期済み: ${historyStatus.count}件`
    historyStatusView.className = "status"
  } else {
    historyStatusView.textContent = `閲覧履歴を同期できません: ${historyStatus.error}`
    historyStatusView.className = "status error"
  }

  const stored = await extensionAPI.storage.local.get(EXCLUSION_STORAGE_KEY)
  exclusionField.value = exclusionList(stored[EXCLUSION_STORAGE_KEY]).join("\n")
}

async function syncHistory() {
  historyStatusView.textContent = "同期中…"
  historyStatusView.className = "status"
  await extensionAPI.runtime.sendMessage({ type: "syncHistoryNow" })
  render()
}

async function clearHistory() {
  const reply = await extensionAPI.runtime.sendMessage({ type: "clearHistory" })
  if (reply && reply.ok) {
    historyStatusView.textContent = "同期済みの閲覧履歴を削除しました"
    historyStatusView.className = "status"
  } else {
    historyStatusView.textContent =
      `削除できません: ${(reply && reply.error) || "no-reply"}`
    historyStatusView.className = "status error"
  }
}

document.getElementById("save").addEventListener("click", async () => {
  await extensionAPI.storage.local.set({ profileName: nameField.value.trim() || DEFAULT_PROFILE_NAME })
  statusView.textContent = "同期中…"
  await extensionAPI.runtime.sendMessage({ type: "syncNow" })
  render()
})

historySyncButton.addEventListener("click", async () => {
  // Not taken again until what this click started is shown
  historySyncButton.disabled = true
  if (!isHistorySyncing) {
    // Asked within the click, as the browser requires
    let granted = false
    try {
      granted = await extensionAPI.permissions.request(HISTORY_PERMISSION)
    } catch (_error) {
      granted = false
    }
    if (!granted) {
      historySyncButton.disabled = false
      historyStatusView.textContent =
        "閲覧履歴へのアクセスが許可されませんでした。ブックマークの同期は続きます"
      historyStatusView.className = "status error"
      return
    }
    await extensionAPI.storage.local.set({ historyEnabled: true })
    await syncHistory()
    return
  }
  await extensionAPI.storage.local.set({ historyEnabled: false })
  await extensionAPI.permissions.remove(HISTORY_PERMISSION).catch(() => false)
  await render()
  if (confirm("同期済みの閲覧履歴も削除しますか")) {
    await clearHistory()
  }
})

historyDaysField.addEventListener("change", async () => {
  const days = historyDays(historyDaysField.value)
  historyDaysField.value = days
  await extensionAPI.storage.local.set({ historyDays: days })
})

// Lines that are not HTTP or HTTPS addresses are shown, and nothing is
// saved until they are fixed
function readExclusions(text) {
  const list = []
  const invalid = []
  text.split("\n").forEach((line, index) => {
    if (!line.trim()) return
    const address = exclusionAddress(line)
    if (!address) invalid.push(index + 1)
    else if (!list.includes(address)) list.push(address)
  })
  return { list, invalid }
}

function showActivePageStatus(text, isError) {
  activePageStatusView.textContent = text
  activePageStatusView.className = isError ? "status error" : "status"
}

// The tab permission is asked for only while some address is listed, and
// within the click, as the browser requires. Independent of the history
document.getElementById("saveExclusions").addEventListener("click", async () => {
  const { list, invalid } = readExclusions(exclusionField.value)
  if (invalid.length > 0) {
    showActivePageStatus(`HTTPまたはHTTPSのURLではない行があります: ${invalid.join("、")}行目`, true)
    return
  }
  if (list.length > 0) {
    let granted = false
    try {
      granted = await extensionAPI.permissions.request(ACTIVE_PAGE_PERMISSION)
    } catch (_error) {
      granted = false
    }
    if (!granted) {
      showActivePageStatus("タブへのアクセスが許可されなかったため、保存していません", true)
      return
    }
  }
  await extensionAPI.storage.local.set({ [EXCLUSION_STORAGE_KEY]: list })
  if (list.length === 0) {
    await extensionAPI.permissions.remove(ACTIVE_PAGE_PERMISSION).catch(() => false)
  }
  await extensionAPI.runtime.sendMessage({ type: "activePageChanged" })
  await render()
  showActivePageStatus(`保存しました: ${list.length}件`, false)
})

syncHistoryButton.addEventListener("click", syncHistory)
document.getElementById("clearHistory").addEventListener("click", async () => {
  await clearHistory()
})

render()
