// @myim-prefix time
// @myim-prefix 0
// @myim-prefix 1
// @myim-prefix 2

// The formats without a setting. `HH` and `H` are the hour, `mm` and `m` the
// minute. One with 半 is offered at 30 minutes only, and one without the
// minute on the hour only
const defaultTimeFormats = ["H時m分", "HH:mm", "H時半"]
// What the selection history keeps of the formats above; others are kept as
// they are written
const timeFormatIDs = {
  "H時m分": "kanji",
  "HH:mm": "numeric",
  "H時半": "half"
}

function candidates(context) {
  const time = parseTime(context)
  if (!time) return []
  const isPanel = context.input === "time"
  const values = []
  const results = []
  for (const format of timeFormats(context, time.minute)) {
    const value = formatClock(format, time.hour, time.minute)
    // Not offered when it is exactly what was typed
    if (value === context.input || values.indexOf(value) >= 0) continue
    values.push(value)
    results.push(isPanel
      ? { value: value, preferenceID: "time_ui:single:" + timeFormatID(format) }
      : value)
  }
  return results
}

function parseTime(context) {
  let hour
  let minute
  if (context.input === "time") {
    const parameters = context.parameters || {}
    hour = Number(parameters.hour)
    minute = Number(parameters.minute)
  } else {
    // HH:MM or HHMM, as typed without the colon
    const match = context.input.match(/^(\d{2}):?(\d{2})$/)
    if (!match) return null
    hour = Number(match[1])
    minute = Number(match[2])
  }
  if (!Number.isInteger(hour) || hour < 0 || hour > 23 ||
      !Number.isInteger(minute) || minute < 0 || minute > 59) {
    return null
  }
  return { hour: hour, minute: minute }
}

// The formats offered at the minute, or the default ones when no format set
// is
function timeFormats(context, minute) {
  const offered = function(format) {
    return isOffered(format, minute)
  }
  const formats = configuredFormats(context, "timeFormats", defaultTimeFormats)
    .filter(isTimeFormat)
    .filter(offered)
  return formats.length ? formats : defaultTimeFormats.filter(offered)
}

function timeFormatID(format) {
  return Object.prototype.hasOwnProperty.call(timeFormatIDs, format)
    ? timeFormatIDs[format]
    : "format:" + format
}

function configuredFormats(context, name, defaults) {
  const configured = (context.settings || {})[name]
  return Array.isArray(configured) && configured.length ? configured : defaults
}

function isTimeFormat(format) {
  return typeof format === "string" && /H/.test(format)
}

function isOffered(format, minute) {
  if (format.includes("半")) return minute === 30
  return !/H/.test(format) || /m/.test(format) || minute === 0
}

function formatClock(format, hour, minute) {
  const values = {
    HH: pad(hour, 2),
    H: String(hour),
    mm: pad(minute, 2),
    m: String(minute)
  }
  return format.replace(/HH|H|mm|m/g, function(token) {
    return values[token]
  })
}

function pad(value, length) {
  return String(value).padStart(length, "0")
}

// The formats offered for a range chosen on the clock's rail, given as
// minutes from 0:00; the end may be 24:00. A format has the start and then
// the end, which begins where a unit comes for the second time. Each end is
// offered as a time is, so hours alone, such as 13〜14時, need both ends to
// be so. Where only one end is at 30 minutes, 半 there is joined with 分 at
// the other
const defaultTimeRangeFormats = [
  "H〜H時",
  "HからH時",
  "H時m分〜H時m分",
  "HH:mm〜HH:mm",
  "H時半〜H時半",
  "HH:mm - HH:mm",
  "H時半からH時半",
  "H:mm〜H:mm"
]
// What the selection history keeps of the formats with the same format of
// the clock at both ends or the hours alone, also of those no longer among
// the default ones; others are kept as they are written
const rangeSeparators = [
  { id: "wave", text: "〜" },
  { id: "hyphen", text: " - " },
  { id: "kara", text: "から" }
]
const rangeFormatDefinitions = rangeSeparators.map(function(separator) {
  return {
    format: "H" + separator.text + "H時",
    id: "hour:" + separator.id
  }
}).concat(...rangeSeparators.map(function(separator) {
  return defaultTimeFormats.map(function(format) {
    return {
      format: format + separator.text + format,
      id: timeFormatIDs[format] + ":" + separator.id
    }
  })
}))

function timeRangeFormats(context) {
  const parameters = context.parameters || {}
  const start = Number(parameters.start)
  const end = Number(parameters.end)
  if (!Number.isInteger(start) || !Number.isInteger(end) ||
      start < 0 || start >= end || end > 24 * 60) {
    return []
  }
  const results = rangeResults(
    configuredFormats(context, "timeRangeFormats", defaultTimeRangeFormats),
    start,
    end
  )
  return results.length
    ? results
    : rangeResults(defaultTimeRangeFormats, start, end)
}

function rangeResults(formats, start, end) {
  const values = []
  const results = []
  for (const format of withMixedFormats(formats, start, end)) {
    const parts = splitRangeFormat(format)
    const value = parts && formatRange(parts, start, end)
    if (!value || values.indexOf(value) >= 0) continue
    values.push(value)
    results.push({
      value: value,
      preferenceID: "time_ui:range:" + rangeFormatID(format)
    })
  }
  return results
}

// Where only one end is at 30 minutes, each format with 半 at both ends is
// followed by the ones with 半 at that end alone, made with the formats with
// 分 that have the same separator. Their IDs are those of the same formats
// when set by the user
function withMixedFormats(formats, start, end) {
  const startsAtHalf = start % 60 === 30
  if (startsAtHalf === (end % 60 === 30)) return formats
  const repeated = formats.map(repeatedClockFormat)
  const minutes = repeated.filter(function(parts) {
    return parts && /m/.test(parts.clock) && parts.clock.includes("分") &&
      !parts.clock.includes("半")
  })
  return [].concat(...formats.map(function(format, index) {
    const half = repeated[index]
    if (!half || !half.clock.includes("半")) return [format]
    const mixed = minutes.filter(function(minute) {
      return minute.separator === half.separator
    }).map(function(minute) {
      return startsAtHalf
        ? half.clock + half.separator + minute.clock
        : minute.clock + half.separator + half.clock
    }).filter(function(format) { return !formats.includes(format) })
    return [format].concat(mixed)
  }))
}

// The format of the clock both ends take and the separator between them, or
// null where the ends differ
function repeatedClockFormat(format) {
  const parts = splitRangeFormat(format)
  if (!parts || !parts.start.startsWith(parts.end)) return null
  return {
    clock: parts.end,
    separator: parts.start.slice(parts.end.length)
  }
}

function rangeFormatID(format) {
  const definition = rangeFormatDefinitions.find(function(definition) {
    return definition.format === format
  })
  return definition ? definition.id : "format:" + format
}

function splitRangeFormat(format) {
  if (!isTimeFormat(format)) return null
  const units = {}
  for (const match of format.matchAll(/HH|H|mm|m/g)) {
    const unit = match[0][0]
    if (units[unit]) {
      return {
        start: format.slice(0, match.index),
        end: format.slice(match.index)
      }
    }
    units[unit] = true
  }
  return null
}

// Null where the format is not offered for the range. An end without the
// hour is offered within the hour only
function formatRange(parts, start, end) {
  const startHour = Math.floor(start / 60)
  const endHour = Math.floor(end / 60)
  if (!isOffered(parts.start, start % 60) || !isOffered(parts.end, end % 60) ||
      (startHour !== endHour &&
       (!/H/.test(parts.start) || !/H/.test(parts.end)))) {
    return null
  }
  return formatClock(parts.start, startHour, start % 60) +
    formatClock(parts.end, endHour, end % 60)
}

// An example of each usable format, for the settings
function formatPreviews(context) {
  const kind = (context.parameters || {}).kind
  if (kind === "timeFormats") {
    return configuredFormats(context, kind, defaultTimeFormats)
      .filter(isTimeFormat)
      .map(function(format) {
        const minute = [5, 0, 30].find(function(minute) {
          return isOffered(format, minute)
        })
        return { value: formatClock(format, 9, minute), label: format }
      })
  }
  if (kind === "timeRangeFormats") {
    const ranges = [
      [540, 600], [570, 645], [555, 630], [570, 630],
      [540, 630], [570, 600], [540, 555]
    ]
    return configuredFormats(context, kind, defaultTimeRangeFormats)
      .map(function(format) {
        const parts = splitRangeFormat(format)
        const range = parts && ranges.find(function(range) {
          return formatRange(parts, range[0], range[1])
        })
        return range && {
          value: formatRange(parts, range[0], range[1]),
          label: format
        }
      }).filter(Boolean)
  }
  return []
}
