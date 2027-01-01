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
      timeFormats,
      configuredFormats(
        context,
        "currentTimeFormats",
        formerCurrentTimeFormats
      )
    )
  }
  if (Object.prototype.hasOwnProperty.call(weekdayReadings, input)) {
    return ["(" + weekdayReadings[input] + ")"]
  }
  return []
}

// The formats without a setting, written with the tokens `format` takes. The
// ones of dates are used for a date and for each end of a range
const defaultDateFormats = ["YYYYMMDD", "M/D(E)", "YYYY/M/D"]
// Scripts share nothing: these two are the same as in `time.js`
const defaultTimeFormats = ["H時m分", "HH:mm", "H時半"]
const defaultRangeSeparators = ["〜", "から"]
// The default ones while the current time had formats of its own
const formerCurrentTimeFormats = ["H:m", "H時m分"]

function configuredFormats(context, name, defaults) {
  const configured = (context.settings || {})[name]
  return Array.isArray(configured) && configured.length ? configured : defaults
}

// A format with 半 is offered at 30 minutes only, and one without the minute
// on the hour only; the default ones are used when no format set is offered
function currentTimeFormats(context, minute) {
  const offered = function(template) {
    return isOfferedTimeFormat(template, minute)
  }
  const formats = configuredFormats(context, "timeFormats", defaultTimeFormats)
    .filter(offered)
  return formats.length ? formats : defaultTimeFormats.filter(offered)
}

function isOfferedTimeFormat(template, minute) {
  if (template.includes("半")) return minute === 30
  return !/H/.test(template) || /m/.test(template) || minute === 0
}

// Two formats can give the same text, such as M/D and MM/DD in December. The
// selection history then goes to the first one among `formerFormats`, which
// it was kept for before the formats were shared, or else to the first one
function dynamicDateTimeCandidates(
  values,
  preferencePrefix,
  formats,
  formerFormats
) {
  return values.map(function(value, index) {
    const former = formats.findIndex(function(template, other) {
      return values[other] === value &&
        (formerFormats || []).includes(template)
    })
    return {
      value: value,
      kind: "dynamic_date_time",
      preferenceID: preferencePrefix + formats[former < 0 ? index : former]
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
  return validDate(year, month, day)
}

// Null for a day there is not
function validDate(year, month, day) {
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
  ).filter(function(candidate, index, values) {
    return candidate !== context.input && values.indexOf(candidate) === index
  })
}

// Selected text that is a date or a range of days, for its other formats.
// The first element tells which: a date as it is typed, marked `input`, or
// the range as it is, marked `range`. Empty for any other text, and for text
// that can be read as more than one value
function dateReconversion(context) {
  const text = context.input
  const now = new Date(context.timestamp)
  const days = withoutTimeFormats(context)
  const dates = readDates(days, text, now)
  const ranges = readDateRanges(days, text, now)
  if (dates.length + ranges.length !== 1) {
    return []
  }
  if (dates.length) {
    return [{ value: dates[0].input, id: "input" }].concat(
      enteredDateFormats(days, dates[0].date)
    )
  }
  const parameters = {
    start: format(ranges[0].start, ["YYYY-MM-DD"])[0],
    end: format(ranges[0].end, ["YYYY-MM-DD"])[0]
  }
  return [{ value: text, id: "range" }].concat(
    calendarRangeFormats(Object.assign({}, days, { parameters: parameters }))
  )
}

// A selected day has no time of day, so the formats asking for one are
// neither read nor offered
function withoutTimeFormats(context) {
  const isDayFormat = function(template) {
    return isDateFormat(template) && !/[Hms]/.test(template)
  }
  return Object.assign({}, context, {
    settings: Object.assign({}, context.settings, {
      dateFormats: configuredFormats(context, "dateFormats", defaultDateFormats)
        .filter(isDayFormat),
      formerDateRangeFormats:
        configuredFormats(context, "formerDateRangeFormats", [])
          .filter(isDayFormat)
    })
  })
}

// Read in selected text whatever the settings are: the forms a date is typed
// in and the formats that are or were the default ones
const readDateFormats = [
  "M/D", "MM/DD", "YYYY/M/D", "YYYY/MM/DD", "YYYYMMDD", "M/D(E)", "M月D日"
]

function readableDateFormats(context) {
  return Array.from(new Set(readDateFormats.concat(
    configuredFormats(context, "dateFormats", defaultDateFormats)
  )))
}

// The dates the whole text can be, each with the input it is typed with
function readDates(context, text, now) {
  const dates = new Map()
  const add = function(date, input) {
    if (!dates.has(date.getTime())) {
      dates.set(date.getTime(), { date: date, input: input })
    }
  }
  const weekday = /^(\d{1,2}\/\d{1,2})\(([日月火水木金土])\)$/.exec(text)
  const input = weekday ? weekday[1] : text
  const entered = parseEnteredDate(input, now)
  if (entered && (!weekday || format(entered, ["E"])[0] === weekday[2])) {
    add(entered, input)
  }
  for (const configured of readableDateFormats(context)) {
    const template = configured.trim()
    for (const reading of readTemplate(template, text, 0)) {
      const day = dayOf(reading.values)
      // The century of a year in two digits is not known
      if (reading.end !== text.length || !day.month || !day.day ||
          (!day.year && /YY/.test(template))) {
        continue
      }
      const date = validDate(
        day.year || upcomingYear(day.month, day.day, now),
        day.month,
        day.day
      )
      if (date && format(date, [template])[0] === text) {
        add(date, format(date, [day.year ? "YYYY/M/D" : "M/D"])[0])
      }
    }
  }
  return Array.from(dates.values())
}

// The ranges the whole text can be, only as `formatCalendarRange` writes them
function readDateRanges(context, text, now) {
  const separators = Array.from(new Set(
    defaultRangeSeparators.concat(rangeSeparators(context))
  )).filter(function(separator) { return text.includes(separator) })
  const definitions = configuredFormats(context, "formerDateRangeFormats", [])
    .concat(Object.keys(calendarRangeFormatIDs))
    .map(calendarRangeDefinition)
    .filter(Boolean)
    .concat(calendarRangeDefinitions(readableDateFormats(context), separators))
  const ranges = new Map()
  for (const definition of definitions) {
    for (const ends of [definition, definition.crossYear].filter(Boolean)) {
      for (const first of readTemplate(ends.start.trimStart(), text, 0)) {
        if (!text.startsWith(definition.separator, first.end)) {
          continue
        }
        const position = first.end + definition.separator.length
        for (const last of readTemplate(ends.end.trimEnd(), text, position)) {
          const range = last.end === text.length && completedRange(
            dayOf(first.values),
            dayOf(last.values),
            /YY/.test(ends.start + ends.end),
            now
          )
          if (range &&
              (formatCalendarRange(definition, range.start, range.end) || "")
                .trim() === text) {
            ranges.set(range.start.getTime() + "-" + range.end.getTime(), range)
          }
        }
      }
    }
  }
  return Array.from(ranges.values())
}

// A month or year written at one end only is the one of both; without any
// year, each end is the upcoming day. Null where something is still missing
function completedRange(first, last, writesYear, now) {
  const startMonth = first.month || last.month
  const endMonth = last.month || first.month
  if (!startMonth || !first.day || !last.day ||
      (writesYear && !first.year && !last.year)) {
    return null
  }
  const start = validDate(
    first.year || last.year || upcomingYear(startMonth, first.day, now),
    startMonth,
    first.day
  )
  const end = validDate(
    last.year || first.year || upcomingYear(endMonth, last.day, now),
    endMonth,
    last.day
  )
  return start && end && start <= end ? { start: start, end: end } : null
}

function dayOf(values) {
  return {
    year: Number(values.YYYY),
    month: Number(values.MM || values.M),
    day: Number(values.DD || values.D)
  }
}

// Every way the text from `position` on begins as `template` writes it: the
// text of each token, and where it ends. At most two for each token of one
// letter, as the same token is the same text throughout
function readTemplate(template, text, position) {
  let readings = [{ values: {}, end: position }]
  template.split(/(YYYY|YY|MM|M|DD|D|E)/).forEach(function(part, index) {
    const isToken = index % 2 === 1
    readings = [].concat(...readings.map(function(reading) {
      let parts = [part]
      if (isToken) {
        parts = reading.values[part]
          ? [reading.values[part]]
          : tokenTexts(part, text.slice(reading.end, reading.end + 4))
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

const tokenPatterns = {
  YYYY: [/^\d{4}/],
  YY: [/^\d{2}/],
  MM: [/^\d{2}/],
  M: [/^[1-9]/, /^[1-9]\d/],
  DD: [/^\d{2}/],
  D: [/^[1-9]/, /^[1-9]\d/],
  E: [/^[日月火水木金土]/]
}

function tokenTexts(token, following) {
  return tokenPatterns[token].map(function(pattern) {
    return (pattern.exec(following) || [])[0]
  }).filter(Boolean)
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

// What the selection history keeps of the ranges offered before the formats
// and separators were set apart; others are kept as they are written. They
// were also the default ones then
const calendarRangeFormatIDs = {
  "M/D〜M/D": "short",
  "YYYY/M/D〜YYYY/M/D": "year",
  "M月D日〜M月D日": "long",
  "M/D(E)〜M/D(E)": "weekday"
}

// Days chosen on the calendar with Shift and the arrow keys: the formats of
// ranges left from before, which cannot be set apart, and then each format
// of a date at both ends with each separator
function calendarRangeFormats(context) {
  const parameters = context.parameters || {}
  const start = parseCalendarDay(parameters.start)
  const end = parseCalendarDay(parameters.end)
  if (!start || !end || start > end) {
    return []
  }
  const formats = configuredFormats(context, "dateFormats", defaultDateFormats)
    .filter(isDateFormat)
  const separators = rangeSeparators(context)
  const results = calendarRangeCandidates(
    context,
    configuredFormats(context, "formerDateRangeFormats", [])
      .map(calendarRangeDefinition)
      .filter(Boolean)
      .concat(calendarRangeDefinitions(formats, separators)),
    start,
    end
  )
  return results.length
    ? results
    : calendarRangeCandidates(
      context,
      calendarRangeDefinitions(defaultDateFormats, separators),
      start,
      end
    )
}

function isDateFormat(template) {
  return /YY|M|D|E/.test(template)
}

function rangeSeparators(context) {
  const separators = configuredFormats(
    context,
    "rangeSeparators",
    defaultRangeSeparators
  ).filter(function(separator) { return separator.trim() })
  return separators.length ? separators : defaultRangeSeparators
}

// `start` and `end` are each end's format, written as `format` takes them;
// `crossYear` is used instead when the range crosses a year, so the dates
// cannot be read as the wrong year, and `crossYear: null` leaves the format
// out there, also where the format with the year is among `formats`
function calendarRangeDefinitions(formats, separators) {
  return [].concat(...separators.map(function(separator) {
    return formats.map(function(template) {
      const dated = withYear(template)
      return {
        template: template + separator + template,
        start: template,
        end: template,
        separator: separator,
        withinMonth: !/M/.test(template),
        crossYear: dated && (dated === template || !formats.includes(dated))
          ? { start: dated, end: dated }
          : null
      }
    })
  }))
}

// Of the formats giving the same text, the history goes to the first one
// offered before the formats were shared, if any
function calendarRangeCandidates(context, definitions, start, end) {
  const former = configuredFormats(
    context,
    "dateRangeFormats",
    Object.keys(calendarRangeFormatIDs)
  )
  const templates = new Map()
  for (const definition of definitions) {
    const value = formatCalendarRange(definition, start, end)
    if (!value) {
      continue
    }
    const template = templates.get(value)
    if (template === undefined ||
        (!former.includes(template) && former.includes(definition.template))) {
      templates.set(value, definition.template)
    }
  }
  return Array.from(templates, function(entry) {
    return {
      value: entry[0],
      kind: "dynamic_date_time",
      preferenceID: "dynamic_calendar:range:" +
        calendarRangeFormatID(entry[1])
    }
  })
}

function calendarRangeFormatID(template) {
  return Object.prototype.hasOwnProperty.call(calendarRangeFormatIDs, template)
    ? calendarRangeFormatIDs[template]
    : "format:" + template
}

// Null where the format is not offered for the range
function formatCalendarRange(definition, start, end) {
  const crossesYear = start.getFullYear() !== end.getFullYear()
  if (crossesYear && !definition.crossYear) {
    return null
  }
  const crossesMonth = crossesYear || start.getMonth() !== end.getMonth()
  if (crossesMonth && definition.withinMonth) {
    return null
  }
  const formats = crossesYear ? definition.crossYear : definition
  const startText = format(start, [formats.start])[0]
  const endText = format(end, [formats.end])[0]
  // Such as the year and month alone, for days in the same month
  if (startText === endText && start < end) {
    return null
  }
  return startText + definition.separator + endText
}

// A format of a whole range. The end begins where a unit comes for the
// second time; null without one
function calendarRangeDefinition(template) {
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
      template: template,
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

// The same day, and days in the same month, in another month and in another
// year, with one and two digits
const comparedDays = [
  ["2026-01-05", "2026-01-05"],
  ["2026-01-05", "2026-01-09"],
  ["2026-01-05", "2026-01-12"],
  ["2026-10-12", "2026-10-15"],
  ["2026-01-05", "2026-02-06"],
  ["2026-09-08", "2026-10-11"],
  ["2026-10-12", "2026-11-13"],
  ["2026-12-30", "2027-01-02"],
  ["2026-01-05", "2027-02-06"],
  ["2026-10-12", "2027-11-13"]
]

// The formats of whole ranges left from before that the formats of a date
// and the separators set now give as well: the same text with the same
// selection history wherever one is offered
function reproducedFormats(context) {
  const kind = (context.parameters || {}).kind
  if (kind !== "formerDateRangeFormats") {
    return []
  }
  const shared = calendarRangeDefinitions(
    configuredFormats(context, "dateFormats", defaultDateFormats)
      .filter(isDateFormat),
    rangeSeparators(context)
  )
  const formers = configuredFormats(context, kind, [])
    .map(calendarRangeDefinition)
    .filter(Boolean)
  const reproduced = new Set()
  const others = new Set()
  for (const days of comparedDays) {
    const [start, end] = days.map(parseCalendarDay)
    const preferences = function(definitions) {
      return new Map(
        calendarRangeCandidates(context, definitions, start, end)
          .map(function(candidate) {
            return [candidate.value, candidate.preferenceID]
          })
      )
    }
    const sharedIDs = preferences(shared)
    const currentIDs = preferences(formers.concat(shared))
    for (const definition of formers) {
      const value = formatCalendarRange(definition, start, end)
      if (!value) {
        continue
      }
      const isSame = sharedIDs.get(value) === currentIDs.get(value)
      ;(isSame ? reproduced : others).add(definition.template)
    }
  }
  return Array.from(reproduced)
    .filter(function(template) { return !others.has(template) })
    .map(function(template) { return { value: template, label: template } })
}

// An example of each usable format, for the settings
function formatPreviews(context) {
  const kind = (context.parameters || {}).kind
  const now = new Date(context.timestamp)
  if (kind === "dateFormats") {
    return configuredFormats(context, kind, defaultDateFormats)
      .filter(isDateFormat)
      .map(function(template) {
        return { value: format(now, [template])[0], label: template }
      })
  }
  if (kind === "timeFormats") {
    return configuredFormats(context, kind, defaultTimeFormats)
      .filter(function(template) { return /H/.test(template) })
      .map(function(template) {
        const minute = [5, 0, 30].find(function(minute) {
          return isOfferedTimeFormat(template, minute)
        })
        now.setHours(9, minute, 0)
        return { value: format(now, [template])[0], label: template }
      })
  }
  if (kind === "formerDateRangeFormats") {
    const start = new Date(now.getFullYear(), 11, 30)
    const end = new Date(now.getFullYear(), 11, 31)
    return configuredFormats(context, kind, []).map(function(template) {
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
  return validDate(Number(match[1]), Number(match[2]), Number(match[3]))
}
