const nameField = document.getElementById("profileName")
const statusView = document.getElementById("status")
const historyToggle = document.getElementById("historyEnabled")
const historyDaysField = document.getElementById("historyDays")
const syncHistoryButton = document.getElementById("syncHistory")
const historyStatusView = document.getElementById("historyStatus")
const HISTORY_PERMISSION = { permissions: ["history"] }
const activePageToggle = document.getElementById("activePageEnabled")
const activePageStatusView = document.getElementById("activePageStatus")
const ACTIVE_PAGE_PERMISSION = { permissions: ["tabs"] }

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
  historyToggle.checked = enabled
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

  const { activePageEnabled } = await extensionAPI.storage.local.get("activePageEnabled")
  activePageToggle.checked = activePageEnabled === true
    && await extensionAPI.permissions.contains(ACTIVE_PAGE_PERMISSION)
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

historyToggle.addEventListener("change", async () => {
  if (historyToggle.checked) {
    // Asked within the click, as the browser requires
    let granted = false
    try {
      granted = await extensionAPI.permissions.request(HISTORY_PERMISSION)
    } catch (_error) {
      granted = false
    }
    if (!granted) {
      historyToggle.checked = false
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

// Independent of the history: each has its own permission
activePageToggle.addEventListener("change", async () => {
  activePageStatusView.textContent = ""
  activePageStatusView.className = "status"
  if (activePageToggle.checked) {
    // Asked within the click, as the browser requires
    let granted = false
    try {
      granted = await extensionAPI.permissions.request(ACTIVE_PAGE_PERMISSION)
    } catch (_error) {
      granted = false
    }
    if (!granted) {
      activePageToggle.checked = false
      activePageStatusView.textContent =
        "タブへのアクセスが許可されませんでした。次入力候補はmyimの設定どおり表示されます"
      activePageStatusView.className = "status error"
      return
    }
    await extensionAPI.storage.local.set({ activePageEnabled: true })
  } else {
    await extensionAPI.storage.local.set({ activePageEnabled: false })
    await extensionAPI.permissions.remove(ACTIVE_PAGE_PERMISSION).catch(() => false)
  }
  await extensionAPI.runtime.sendMessage({ type: "activePageChanged" })
  render()
})

syncHistoryButton.addEventListener("click", syncHistory)
document.getElementById("clearHistory").addEventListener("click", async () => {
  await clearHistory()
})

render()
