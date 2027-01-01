// @myim-prefix 

function candidates(context) {
  const input = context.input.toLowerCase()
  if (input !== "calendar" &&
      (!context.settings.dateTimeCandidatesEnabled ||
       context.settings.dateTimeCandidatesEnabled[0] !== "true")) {
    return []
  }
  const dateFormats = configuredFormats(
    context,
    "dateFormats",
    defaultDateFormats
  )
  const dayOffsets = {
    ototoi: -2,
    sakujitu: -1,
    kinou: -1,
    kyou: 0,
    asu: 1,
    ashita: 1,
    asatte: 2
  }
  const timeReadings = ["ima", "jikoku", "genzaijikoku"]
  const weekdayReadings = {
    nichi: "日",
    nichiyou: "日",
    nichiyoubi: "日",
    getsu: "月",
    getsuyou: "月",
    getsuyoubi: "月",
    ka: "火",
    kayou: "火",
    kayoubi: "火",
    sui: "水",
    suiyou: "水",
    suiyoubi: "水",
    moku: "木",
    mokuyou: "木",
    mokuyoubi: "木",
    kin: "金",
    kinyou: "金",
    kinyoubi: "金",
    do: "土",
    doyou: "土",
    doyoubi: "土"
  }
  const now = new Date(context.timestamp)
  const enteredDate = parseEnteredDate(input, now)

  if (input === "calendar") {
    return dynamicDateTimeCandidates(
      format(now, dateFormats),
      "dynamic_calendar:",
      dateFormats
    )
  }
  if (enteredDate) {
    return enteredDateFormats(context, enteredDate)
  }
  if (Object.prototype.hasOwnProperty.call(dayOffsets, input)) {
    now.setDate(now.getDate() + dayOffsets[input])
    return dynamicDateTimeCandidates(
      format(now, dateFormats),
      "dynamic_date:" + input + ":",
      dateFormats
    )
  }
  if (timeReadings.indexOf(input) >= 0) {
    const timeFormats = currentTimeFormats(context, now.getMinutes())
    return dynamicDateTimeCandidates(
      format(now, timeFormats),
      "dynamic_time:" + input + ":",
      timeFormats
    )
  }
  if (Object.prototype.hasOwnProperty.call(weekdayReadings, input)) {
    return ["(" + weekdayReadings[input] + ")"]
  }
  return []
}

// The formats without a setting, written with the tokens `format` takes
const defaultDateFormats = ["YYYYMMDD", "M/D(E)"]
const defaultCurrentTimeFormats = ["H:m", "H時m分"]

function configuredFormats(context, name, defaults) {
  const configured = (context.settings || {})[name]
  return Array.isArray(configured) && configured.length ? configured : defaults
}

// A format with 半 is offered at 30 minutes only, and one without the minute
// on the hour only; the default ones are used when no format set is offered
function currentTimeFormats(context, minute) {
  const formats = configuredFormats(
    context,
    "currentTimeFormats",
    defaultCurrentTimeFormats
  ).filter(function(template) {
    return isOfferedTimeFormat(template, minute)
  })
  return formats.length ? formats : defaultCurrentTimeFormats
}

function isOfferedTimeFormat(template, minute) {
  if (template.includes("半")) return minute === 30
  return !/H/.test(template) || /m/.test(template) || minute === 0
}

// Two formats can give the same text, such as M/D and MM/DD in December
function dynamicDateTimeCandidates(values, preferencePrefix, formats) {
  return values.map(function(value, index) {
    return {
      value: value,
      kind: "dynamic_date_time",
      preferenceID: preferencePrefix + formats[index]
    }
  }).filter(function(candidate, index) {
    return values.indexOf(candidate.value) === index
  })
}

// The year of a month and day typed without one: this year from the local
// day of `now` on, today included, and the next year for earlier days
function upcomingYear(month, day, now) {
  const currentMonth = now.getMonth() + 1
  const isPast = month < currentMonth ||
    (month === currentMonth && day < now.getDate())
  return now.getFullYear() + (isPast ? 1 : 0)
}

function parseEnteredDate(input, now) {
  let year
  let month
  let day
  let match = input.match(/^(\d{1,2})\/(\d{1,2})$/)
  if (match) {
    month = Number(match[1])
    day = Number(match[2])
    year = upcomingYear(month, day, now)
  } else if ((match = input.match(/^(\d{4})\/(\d{1,2})\/(\d{1,2})$/))) {
    year = Number(match[1])
    month = Number(match[2])
    day = Number(match[3])
  } else if (/^\d{4}$/.test(input)) {
    month = Number(input.slice(0, 2))
    day = Number(input.slice(2, 4))
    year = upcomingYear(month, day, now)
  } else if (/^\d{8}$/.test(input)) {
    year = Number(input.slice(0, 4))
    month = Number(input.slice(4, 6))
    day = Number(input.slice(6, 8))
  } else {
    return null
  }
  const date = new Date(year, month - 1, day)
  if (date.getFullYear() !== year ||
      date.getMonth() !== month - 1 ||
      date.getDate() !== day) {
    return null
  }
  return date
}

// The formats set for dates, without the text given itself
function enteredDateFormats(context, date) {
  return format(
    date,
    configuredFormats(context, "dateFormats", defaultDateFormats)
  ).filter(function(candidate) {
    return candidate !== context.input
  })
}

// Selected text that is a date: the date as it is typed, without a weekday,
// marked by its `id`, and then its other formats. Empty for any other text
function dateReconversion(context) {
  const text = context.input
  const weekday = /^(\d{1,2}\/\d{1,2})\(([日月火水木金土])\)$/.exec(text)
  const input = weekday ? weekday[1] : text
  const date = parseEnteredDate(input, new Date(context.timestamp))
  if (!date || (weekday && format(date, ["E"])[0] !== weekday[2])) {
    return []
  }
  return [{ value: input, id: "input" }].concat(
    enteredDateFormats(context, date)
  )
}

function format(date, formats) {
  const weekdays = ["日", "月", "火", "水", "木", "金", "土"]
  const values = {
    E: weekdays[date.getDay()],
    YYYY: pad(date.getFullYear(), 4),
    YY: pad(date.getFullYear() % 100, 2),
    MM: pad(date.getMonth() + 1, 2),
    M: String(date.getMonth() + 1),
    DD: pad(date.getDate(), 2),
    D: String(date.getDate()),
    HH: pad(date.getHours(), 2),
    H: String(date.getHours()),
    mm: pad(date.getMinutes(), 2),
    m: String(date.getMinutes()),
    ss: pad(date.getSeconds(), 2),
    s: String(date.getSeconds())
  }
  const tokens = ["YYYY", "YY", "MM", "DD", "HH", "mm", "ss", "M", "D", "H", "m", "s", "E"]
  return formats.map(function(template) {
    return tokens.reduce(function(result, token) {
      return result.split(token).join(values[token])
    }, template)
  })
}

function pad(value, length) {
  return String(value).padStart(length, "0")
}

// Formats of days chosen on the calendar with Shift and the arrow keys.
// `start` and `end` are each end's format, written as `format` takes them;
// `crossYear` is used instead when the range crosses a year, so the dates
// cannot be read as the wrong year, and `crossYear: null` leaves the format
// out there. `separator` overrides `calendarRangeSeparator`, and `id` is
// what the selection history keeps. These are the formats without a setting;
// one set is written as the start and then the end, such as M/D〜M/D
const calendarRangeSeparator = "〜"
const calendarRangeFormatDefinitions = [
  {
    id: "short",
    start: "M/D",
    end: "M/D",
    crossYear: null
  },
  { id: "year", start: "YYYY/M/D", end: "YYYY/M/D" },
  {
    id: "long",
    start: "M月D日",
    end: "M月D日",
    crossYear: { start: "YYYY年M月D日", end: "YYYY年M月D日" }
  },
  {
    id: "weekday",
    start: "M/D(E)",
    end: "M/D(E)",
    crossYear: { start: "YYYY/M/D(E)", end: "YYYY/M/D(E)" }
  }
]

function calendarRangeFormats(context) {
  const parameters = context.parameters || {}
  const start = parseCalendarDay(parameters.start)
  const end = parseCalendarDay(parameters.end)
  if (!start || !end || start > end) {
    return []
  }
  const results = calendarRangeCandidates(
    configuredFormats(context, "dateRangeFormats", [])
      .map(calendarRangeDefinition)
      .filter(Boolean),
    start,
    end
  )
  return results.length
    ? results
    : calendarRangeCandidates(calendarRangeFormatDefinitions, start, end)
}

function calendarRangeCandidates(definitions, start, end) {
  const seen = {}
  const results = []
  for (const definition of definitions) {
    const value = formatCalendarRange(definition, start, end)
    if (!value || seen[value]) {
      continue
    }
    seen[value] = true
    results.push({
      value: value,
      kind: "dynamic_date_time",
      preferenceID: "dynamic_calendar:range:" + definition.id
    })
  }
  return results
}

// Null where the format is not offered for the range
function formatCalendarRange(definition, start, end) {
  const crossesYear = start.getFullYear() !== end.getFullYear()
  if (crossesYear && definition.crossYear === null) {
    return null
  }
  const crossesMonth = crossesYear || start.getMonth() !== end.getMonth()
  if (crossesMonth && definition.withinMonth) {
    return null
  }
  const formats = crossesYear && definition.crossYear
    ? definition.crossYear
    : definition
  const separator = definition.separator === undefined
    ? calendarRangeSeparator
    : definition.separator
  return format(start, [formats.start])[0] + separator +
    format(end, [formats.end])[0]
}

function calendarRangeTemplate(definition) {
  return definition.start + calendarRangeSeparator + definition.end
}

// A format set, or the default one it is the same as, which keeps its `id`.
// The end begins where a unit comes for the second time; null without one
function calendarRangeDefinition(template) {
  const known = calendarRangeFormatDefinitions.find(function(definition) {
    return calendarRangeTemplate(definition) === template
  })
  if (known) {
    return known
  }
  const units = {}
  for (const match of template.matchAll(/YYYY|YY|MM|M|DD|D|E/g)) {
    const unit = match[0][0]
    if (!units[unit]) {
      units[unit] = true
      continue
    }
    const start = template.slice(0, match.index)
    const end = template.slice(match.index)
    const startWithYear = withYear(start)
    const endWithYear = withYear(end)
    return {
      id: "format:" + template,
      start: start,
      end: end,
      separator: "",
      withinMonth: !/M/.test(start) || !/M/.test(end),
      crossYear: startWithYear && endWithYear
        ? { start: startWithYear, end: endWithYear }
        : null
    }
  }
  return null
}

// The year is put before the month, written as the month and day are
function withYear(part) {
  if (/YY/.test(part)) {
    return part
  }
  const match = /(?:MM|M)(.?)/.exec(part)
  if (!match) {
    return null
  }
  let separator = "/"
  if (match[1] === "月") {
    separator = "年"
  } else if (/[-.]/.test(match[1])) {
    separator = match[1]
  } else if (/[DE]/.test(match[1])) {
    separator = ""
  }
  return part.slice(0, match.index) + "YYYY" + separator +
    part.slice(match.index)
}

// An example of each usable format, for the settings
function formatPreviews(context) {
  const kind = (context.parameters || {}).kind
  const now = new Date(context.timestamp)
  if (kind === "dateFormats") {
    return configuredFormats(context, kind, defaultDateFormats)
      .filter(function(template) { return /YY|M|D|E/.test(template) })
      .map(function(template) {
        return { value: format(now, [template])[0], label: template }
      })
  }
  if (kind === "currentTimeFormats") {
    return configuredFormats(context, kind, defaultCurrentTimeFormats)
      .filter(function(template) { return /H/.test(template) })
      .map(function(template) {
        const minute = [5, 0, 30].find(function(minute) {
          return isOfferedTimeFormat(template, minute)
        })
        now.setHours(9, minute, 0)
        return { value: format(now, [template])[0], label: template }
      })
  }
  if (kind === "dateRangeFormats") {
    const start = new Date(now.getFullYear(), 11, 30)
    const end = new Date(now.getFullYear(), 11, 31)
    return configuredFormats(
      context,
      kind,
      calendarRangeFormatDefinitions.map(calendarRangeTemplate)
    ).map(function(template) {
      const definition = calendarRangeDefinition(template)
      return definition && {
        value: formatCalendarRange(definition, start, end),
        label: template
      }
    }).filter(Boolean)
  }
  return []
}

// A `YYYY-MM-DD` day as a local date, so the time zone does not move it
function parseCalendarDay(text) {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(text || ""))
  if (!match) {
    return null
  }
  const year = Number(match[1])
  const month = Number(match[2])
  const day = Number(match[3])
  const date = new Date(year, month - 1, day)
  if (date.getFullYear() !== year ||
      date.getMonth() !== month - 1 ||
      date.getDate() !== day) {
    return null
  }
  return date
}
