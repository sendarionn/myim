// @myim-prefix 

function candidates(context) {
  const input = context.input.toLowerCase()
  if (input !== "calendar" &&
      (!context.settings.dateTimeCandidatesEnabled ||
       context.settings.dateTimeCandidatesEnabled[0] !== "true")) {
    return []
  }
  const dateFormats = ["YYYYMMDD", "M/D(E)"]
  const timeFormats = ["H:m", "H時m分"]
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
    return format(enteredDate, dateFormats).filter(function(candidate) {
      return candidate !== context.input
    })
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

function dynamicDateTimeCandidates(values, preferencePrefix, formats) {
  return values.map(function(value, index) {
    return {
      value: value,
      kind: "dynamic_date_time",
      preferenceID: preferencePrefix + formats[index]
    }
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
// what the selection history keeps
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
  const crossesYear = start.getFullYear() !== end.getFullYear()
  const seen = {}
  const results = []
  for (const definition of calendarRangeFormatDefinitions) {
    if (crossesYear && definition.crossYear === null) {
      continue
    }
    const formats = crossesYear && definition.crossYear
      ? definition.crossYear
      : definition
    const separator = definition.separator || calendarRangeSeparator
    const value = format(start, [formats.start])[0] + separator +
      format(end, [formats.end])[0]
    if (seen[value]) {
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
