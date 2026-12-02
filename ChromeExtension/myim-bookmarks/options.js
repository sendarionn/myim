const nameField = document.getElementById("profileName")
const statusView = document.getElementById("status")
const historyToggle = document.getElementById("historyEnabled")
const historyDaysField = document.getElementById("historyDays")
const syncHistoryButton = document.getElementById("syncHistory")
const historyStatusView = document.getElementById("historyStatus")
const HISTORY_PERMISSION = { permissions: ["history"] }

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
  } = await chrome.storage.local.get([
    "profileName",
    "lastSync",
    "historyEnabled",
    "historyDays",
    "historyStatus"
  ])
  nameField.value = profileName || "Chrome"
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
      "Scripts/install-chrome-bookmark-host.shでの登録を確認してください"
    statusView.className = "status error"
  }

  const granted = await chrome.permissions.contains(HISTORY_PERMISSION)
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
}

async function syncHistory() {
  historyStatusView.textContent = "同期中…"
  historyStatusView.className = "status"
  await chrome.runtime.sendMessage({ type: "syncHistoryNow" })
  render()
}

async function clearHistory() {
  const reply = await chrome.runtime.sendMessage({ type: "clearHistory" })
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
  await chrome.storage.local.set({ profileName: nameField.value.trim() || "Chrome" })
  statusView.textContent = "同期中…"
  await chrome.runtime.sendMessage({ type: "syncNow" })
  render()
})

historyToggle.addEventListener("change", async () => {
  if (historyToggle.checked) {
    // Asked within the click, as Chrome requires
    let granted = false
    try {
      granted = await chrome.permissions.request(HISTORY_PERMISSION)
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
    await chrome.storage.local.set({ historyEnabled: true })
    await syncHistory()
    return
  }
  await chrome.storage.local.set({ historyEnabled: false })
  await chrome.permissions.remove(HISTORY_PERMISSION).catch(() => false)
  await render()
  if (confirm("同期済みの閲覧履歴も削除しますか")) {
    await clearHistory()
  }
})

historyDaysField.addEventListener("change", async () => {
  const days = historyDays(historyDaysField.value)
  historyDaysField.value = days
  await chrome.storage.local.set({ historyDays: days })
})

syncHistoryButton.addEventListener("click", syncHistory)
document.getElementById("clearHistory").addEventListener("click", async () => {
  await clearHistory()
})

render()
