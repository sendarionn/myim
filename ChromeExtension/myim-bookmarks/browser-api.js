// What differs between Chrome and Firefox, for background.js and
// options.js alike: Firefox's promise-based `browser` namespace is used
// where it exists, and Chrome's `chrome` otherwise. Which browser this is
// goes with every message, so myim keeps each browser's profiles apart.

const extensionAPI = globalThis.browser ?? globalThis.chrome
const BROWSER_KIND = typeof globalThis.browser?.runtime?.getBrowserInfo === "function"
  ? "firefox"
  : "chrome"
const DEFAULT_PROFILE_NAME = BROWSER_KIND === "firefox" ? "Firefox" : "Chrome"

// Firefox has no event for some of Chrome's, as bookmarks reordered
function addListenerIfPresent(event, listener) {
  if (event && typeof event.addListener === "function") {
    event.addListener(listener)
  }
}
