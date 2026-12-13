// Shared by background.js and options.js. Which browser this is goes with
// every message, as myim has kept profiles apart by browser
const extensionAPI = globalThis.chrome
const BROWSER_KIND = "chrome"
const DEFAULT_PROFILE_NAME = "Chrome"

// Events that a browser version may lack are registered only when present
function addListenerIfPresent(event, listener) {
  if (event && typeof event.addListener === "function") {
    event.addListener(listener)
  }
}
