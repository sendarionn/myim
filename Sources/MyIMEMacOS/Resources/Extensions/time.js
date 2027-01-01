// @myim-prefix time
// @myim-prefix 0
// @myim-prefix 1
// @myim-prefix 2

// The formats without a setting, used for a time and for each end of a range.
// `HH` and `H` are the hour, `mm` and `m` the minute. One with 半 is offered
// at 30 minutes only, and one without the minute on the hour only.
// Scripts share nothing: these two are the same as in `datetime.js`
const defaultTimeFormats = ["H時m分", "HH:mm", "H時半"]
const defaultRangeSeparators = ["〜", "から"]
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
  const formats = clockFormats(context).filter(offered)
  return formats.length ? formats : defaultTimeFormats.filter(offered)
}

// Without the formats only the current time can fill in, as nothing but the
// hour and minute is known here
function clockFormats(context) {
  return configuredFormats(context, "timeFormats", defaultTimeFormats)
    .filter(function(format) {
      return isTimeFormat(format) && !/YY|M|D|E|s/.test(format)
    })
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

// The formats of whole ranges that were the default ones, before those of a
// time were used for each end
const formerDefaultRangeFormats = [
  "H〜H時",
  "HからH時",
  "H時m分〜H時m分",
  "HH:mm〜HH:mm",
  "H時半〜H時半",
  "HH:mm - HH:mm",
  "H時半からH時半",
  "H:mm〜H:mm"
]
// What the selection history keeps of the ranges with the same format of the
// clock at both ends or the hours alone; others are kept as they are written
const separatorDefinitions = [
  { id: "wave", text: "〜" },
  { id: "hyphen", text: " - " },
  { id: "kara", text: "から" }
]
const rangeFormatDefinitions = separatorDefinitions.map(function(separator) {
  return {
    format: "H" + separator.text + "H時",
    id: "hour:" + separator.id
  }
}).concat(...separatorDefinitions.map(function(separator) {
  return Object.keys(timeFormatIDs).map(function(format) {
    return {
      format: format + separator.text + format,
      id: timeFormatIDs[format] + ":" + separator.id
    }
  })
}))

// The formats offered for a range chosen on the clock's rail, given as
// minutes from 0:00; the end may be 24:00. Those of ranges left from before,
// which cannot be set apart, come first, and then the formats of a time at
// both ends with each separator
function timeRangeFormats(context) {
  const parameters = context.parameters || {}
  const start = Number(parameters.start)
  const end = Number(parameters.end)
  if (!Number.isInteger(start) || !Number.isInteger(end) ||
      start < 0 || start >= end || end > 24 * 60) {
    return []
  }
  const separators = rangeSeparators(context)
  const results = rangeResults(
    context,
    configuredFormats(context, "formerTimeRangeFormats", [])
      .map(splitRangeFormat)
      .filter(Boolean)
      .concat(rangeDefinitions(clockFormats(context), separators, start, end)),
    start,
    end
  )
  return results.length
    ? results
    : rangeResults(
      context,
      rangeDefinitions(defaultTimeFormats, separators, start, end),
      start,
      end
    )
}

function rangeSeparators(context) {
  const separators = configuredFormats(
    context,
    "rangeSeparators",
    defaultRangeSeparators
  ).filter(function(separator) { return separator.trim() })
  return separators.length ? separators : defaultRangeSeparators
}

// Of the formats giving the same text, the history goes to the first one
// offered before the formats were shared, if any
function rangeResults(context, definitions, start, end) {
  const former = configuredFormats(
    context,
    "timeRangeFormats",
    formerDefaultRangeFormats
  )
  const formats = new Map()
  for (const parts of definitions) {
    const value = formatRange(parts, start, end)
    if (!value) continue
    const format = formats.get(value)
    if (format === undefined ||
        (!former.includes(format) && former.includes(parts.format))) {
      formats.set(value, parts.format)
    }
  }
  return Array.from(formats, function(entry) {
    return {
      value: entry[0],
      preferenceID: "time_ui:range:" + rangeFormatID(entry[1])
    }
  })
}

// The hours alone, such as 13〜14時, come first where a format writes the
// hour with 時. Where only one end is at 30 minutes, 半 there is joined with
// 分 at the other, after the format with 半
function rangeDefinitions(clocks, separators, start, end) {
  const startsAtHalf = start % 60 === 30
  const isMixed = startsAtHalf !== (end % 60 === 30)
  const minutes = clocks.filter(function(clock) {
    return /m/.test(clock) && clock.includes("分") && !clock.includes("半")
  })
  const hours = clocks.map(function(clock) {
    return (/^(HH?)時(?:mm?分)?$/.exec(clock) || [])[1]
  }).filter(Boolean)
  const results = []
  for (const separator of separators) {
    for (const hour of hours) {
      results.push(rangeDefinition(hour, separator, hour + "時"))
    }
  }
  for (const separator of separators) {
    for (const clock of clocks) {
      results.push(rangeDefinition(clock, separator, clock))
      if (!isMixed || !clock.includes("半")) continue
      for (const minute of minutes) {
        results.push(startsAtHalf
          ? rangeDefinition(clock, separator, minute)
          : rangeDefinition(minute, separator, clock))
      }
    }
  }
  return results
}

function rangeDefinition(start, separator, end) {
  return {
    format: start + separator + end,
    start: start,
    separator: separator,
    end: end
  }
}

function rangeFormatID(format) {
  const definition = rangeFormatDefinitions.find(function(definition) {
    return definition.format === format
  })
  return definition ? definition.id : "format:" + format
}

// A format of a whole range. The end begins where a unit comes for the
// second time; null without one
function splitRangeFormat(format) {
  if (!isTimeFormat(format)) return null
  const units = {}
  for (const match of format.matchAll(/HH|H|mm|m/g)) {
    const unit = match[0][0]
    if (units[unit]) {
      return {
        format: format,
        start: format.slice(0, match.index),
        separator: "",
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
  return formatClock(parts.start, startHour, start % 60) + parts.separator +
    formatClock(parts.end, endHour, end % 60)
}

// Read in selected text whatever the settings are: the formats that are or
// were the default ones, and the hour alone
const readTimeFormats = ["HH:mm", "H:mm", "H時m分", "H時半", "H時"]

// Selected text, given as the parameter `text`, that is a time or a range of
// times, for its other formats. The first element tells which: a time as it
// is typed, marked `input`, or the range as it is, marked `range`. Empty for
// any other text, and for text that can be read as more than one value
function timeReconversion(context) {
  const text = (context.parameters || {}).text || ""
  const times = readTimes(context, text)
  const ranges = readTimeRanges(context, text)
  if (times.length + ranges.length !== 1) return []
  if (times.length) {
    const time = times[0]
    const input = /^\d{2}:?\d{2}$/.test(text)
      ? text
      : formatClock("HH:mm", time.hour, time.minute)
    return [{ value: input, id: "input" }].concat(
      timeFormats(context, time.minute).map(function(format) {
        return formatClock(format, time.hour, time.minute)
      })
    )
  }
  return [{ value: text, id: "range" }].concat(
    timeRangeFormats(Object.assign({}, context, { parameters: ranges[0] }))
  )
}

function readableClockFormats(context) {
  return Array.from(new Set(readTimeFormats.concat(clockFormats(context))))
}

// The times the whole text can be
function readTimes(context, text) {
  const times = new Map()
  const entered = parseTime({ input: text })
  if (entered) times.set(entered.hour * 60 + entered.minute, entered)
  for (const configured of readableClockFormats(context)) {
    const format = configured.trim()
    for (const reading of readFormat(format, text, 0)) {
      const hour = hourOf(reading.values)
      const minute = minuteOf(reading.values, format)
      if (reading.end === text.length && hour < 24 && minute < 60 &&
          isOffered(format, minute) &&
          formatClock(format, hour, minute) === text) {
        times.set(hour * 60 + minute, { hour: hour, minute: minute })
      }
    }
  }
  return Array.from(times.values())
}

// The ranges the whole text can be, only as `formatRange` writes them, in
// minutes from 0:00
function readTimeRanges(context, text) {
  const clocks = readableClockFormats(context)
  const separators = Array.from(new Set(
    defaultRangeSeparators.concat(rangeSeparators(context))
  )).filter(function(separator) { return text.includes(separator) })
  const definitions = configuredFormats(context, "formerTimeRangeFormats", [])
    .concat(formerDefaultRangeFormats)
    .map(splitRangeFormat)
    .filter(Boolean)
    // With 30 minutes at either end, for 半 and 分 together
    .concat(rangeDefinitions(clocks, separators, 30, 60))
    .concat(rangeDefinitions(clocks, separators, 0, 30))
  const ranges = new Map()
  for (const parts of definitions) {
    for (const first of readFormat(parts.start.trimStart(), text, 0)) {
      if (!text.startsWith(parts.separator, first.end)) continue
      const position = first.end + parts.separator.length
      for (const last of readFormat(parts.end.trimEnd(), text, position)) {
        // An hour written at one end only is the one of both
        const startMinute = minuteOf(first.values, parts.start)
        const endMinute = minuteOf(last.values, parts.end)
        const start = hourOf(first.values, last.values) * 60 + startMinute
        const end = hourOf(last.values, first.values) * 60 + endMinute
        if (last.end === text.length && startMinute < 60 && endMinute < 60 &&
            start < end && end <= 24 * 60 &&
            (formatRange(parts, start, end) || "").trim() === text) {
          ranges.set(start + "-" + end, { start: start, end: end })
        }
      }
    }
  }
  return Array.from(ranges.values())
}

function hourOf(values, others) {
  const other = others || {}
  return Number(values.HH || values.H || other.HH || other.H)
}

// A format without the minute is for 30 minutes with 半, and for the hour
// otherwise
function minuteOf(values, format) {
  return Number(values.mm || values.m || (format.includes("半") ? 30 : 0))
}

// Every way the text from `position` on begins as `format` writes it: the
// text of each token, and where it ends. At most two for each token of one
// letter, as the same token is the same text throughout
function readFormat(format, text, position) {
  let readings = [{ values: {}, end: position }]
  format.split(/(HH|H|mm|m)/).forEach(function(part, index) {
    const isToken = index % 2 === 1
    readings = [].concat(...readings.map(function(reading) {
      let parts = [part]
      if (isToken) {
        parts = reading.values[part]
          ? [reading.values[part]]
          : tokenTexts(part, text.slice(reading.end, reading.end + 2))
      }
      return parts.filter(function(value) {
        return text.startsWith(value, reading.end)
      }).map(function(value) {
        return {
          values: isToken
            ? Object.assign({}, reading.values, { [part]: value })
            : reading.values,
          end: reading.end + value.length
        }
      })
    }))
  })
  return readings
}

function tokenTexts(token, following) {
  const patterns = token.length === 1 ? [/^\d/, /^[1-9]\d/] : [/^\d\d/]
  return patterns.map(function(pattern) {
    return (pattern.exec(following) || [])[0]
  }).filter(Boolean)
}

// Every pair of these minutes within an hour and into the next one, as the
// formats offered and the text they give depend on both ends
const comparedRanges = [].concat(...[8, 9, 10].map(function(hour) {
  const minutes = [0, 5, 30, 45]
  return [].concat(...minutes.map(function(start) {
    return minutes.concat(minutes.map(function(end) { return end + 60 }))
      .filter(function(end) { return end > start })
      .map(function(end) { return [hour * 60 + start, hour * 60 + end] })
  }))
}))

// The formats of whole ranges left from before that the formats of a time
// and the separators set now give as well: the same text with the same
// selection history wherever one is offered. With 半 at one end and 分 at the
// other, 30 minutes at both ends are left out of this, as they are written
// alike there
function reproducedFormats(context) {
  const kind = (context.parameters || {}).kind
  if (kind !== "formerTimeRangeFormats") return []
  const clocks = clockFormats(context)
  const separators = rangeSeparators(context)
  const formers = configuredFormats(context, kind, [])
    .map(splitRangeFormat)
    .filter(Boolean)
  const mixed = rangeDefinitions(clocks, separators, 30, 60)
    .concat(rangeDefinitions(clocks, separators, 0, 30))
    .map(function(parts) { return parts.format })
  const reproduced = new Set()
  const others = new Set()
  for (const [start, end] of comparedRanges) {
    const preferences = function(definitions) {
      return new Map(rangeResults(context, definitions, start, end)
        .map(function(result) { return [result.value, result.preferenceID] }))
    }
    const shared = rangeDefinitions(clocks, separators, start, end)
    const sharedIDs = preferences(shared)
    const currentIDs = preferences(formers.concat(shared))
    const isHalfAtBoth = start % 60 === 30 && end % 60 === 30
    for (const parts of formers) {
      const value = formatRange(parts, start, end)
      if (!value || (isHalfAtBoth && mixed.includes(parts.format))) continue
      const isSame = sharedIDs.get(value) === currentIDs.get(value)
      ;(isSame ? reproduced : others).add(parts.format)
    }
  }
  return Array.from(reproduced)
    .filter(function(format) { return !others.has(format) })
    .map(function(format) { return { value: format, label: format } })
}

// An example of each usable separator and format of a whole range, for the
// settings;the one of a time is in `datetime.js`, which knows all its units
function formatPreviews(context) {
  const kind = (context.parameters || {}).kind
  if (kind === "rangeSeparators") {
    return configuredFormats(context, kind, defaultRangeSeparators)
      .filter(function(separator) { return separator.trim() })
      .map(function(separator) {
        return {
          value: formatRange(
            rangeDefinition("HH:mm", separator, "HH:mm"),
            570,
            705
          ),
          label: separator
        }
      })
  }
  if (kind === "formerTimeRangeFormats") {
    const ranges = [
      [540, 600], [570, 645], [555, 630], [570, 630],
      [540, 630], [570, 600], [540, 555]
    ]
    return configuredFormats(context, kind, [])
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
