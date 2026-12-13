// The addresses where myim offers no next input. They are kept in this
// profile's storage and compared here, so the address of a page never
// leaves the browser: myim hears only whether the page in front is one

const EXCLUSION_STORAGE_KEY = "nextInputExclusionURLs"
const EXCLUSION_MAX_LENGTH = 4096

// The scheme, host, port and path of an HTTP or HTTPS address, without the
// query and fragment, or null. The host is lower case and a default port
// is left out, as the browser writes them
function exclusionAddress(text) {
  if (typeof text !== "string") return null
  const trimmed = text.trim()
  if (!trimmed || trimmed.length > EXCLUSION_MAX_LENGTH
      || /[\s\u0000-\u001f\u007f]/.test(trimmed)) return null
  let url
  try {
    url = new URL(trimmed)
  } catch (_error) {
    return null
  }
  if ((url.protocol !== "http:" && url.protocol !== "https:") || !url.hostname) return null
  const address = url.origin + url.pathname
  return address.length <= EXCLUSION_MAX_LENGTH ? address : null
}

// Valid addresses once each, in their order
function exclusionList(values) {
  const list = []
  for (const value of Array.isArray(values) ? values : []) {
    const address = exclusionAddress(value)
    if (address && !list.includes(address)) list.push(address)
  }
  return list
}

// The same scheme, host and port, and a path that begins with the
// registered one at a "/": /spreadsheets/ covers /spreadsheets and
// everything under it but not /spreadsheets2
function exclusionCovers(registered, page) {
  const entry = new URL(registered)
  const shown = new URL(page)
  if (entry.origin !== shown.origin) return false
  const path = entry.pathname
  if (path === "/") return true
  if (path.endsWith("/")) {
    return shown.pathname.startsWith(path) || shown.pathname === path.slice(0, -1)
  }
  return shown.pathname === path || shown.pathname.startsWith(path + "/")
}

function isExcludedPage(list, url) {
  const page = exclusionAddress(url)
  return page !== null && list.some((registered) => exclusionCovers(registered, page))
}
