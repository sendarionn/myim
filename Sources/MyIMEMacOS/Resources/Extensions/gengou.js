// @myim-prefix gengou
// @myim-prefix nengou

// The formats without a setting. `G` is the name of the era, `A` its letter,
// `Y` its year and `YY` the year in two digits
const defaultEraFormats = ["GY年", "AY"]

// Newest first; each era lasts until the start of the one before it here
const eras = [
  { name: "令和", symbol: "R", start: new Date(2019, 4, 1), baseYear: 2018 },
  { name: "平成", symbol: "H", start: new Date(1989, 0, 8), baseYear: 1988 },
  { name: "昭和", symbol: "S", start: new Date(1926, 11, 25), baseYear: 1925 },
  { name: "大正", symbol: "T", start: new Date(1912, 6, 30), baseYear: 1911 },
  { name: "明治", symbol: "M", start: new Date(1868, 0, 25), baseYear: 1867 }
]

function candidates(context) {
  const input = context.input.toLowerCase()
  let years = []
  if (input === "gengou" || input === "nengou") {
    const era = japaneseEra(new Date(context.timestamp))
    years = era ? [era] : []
  } else {
    const match = input.match(/^nengou(\d{4})$/)
    years = match ? erasOfYear(Number(match[1])) : []
  }
  const formats = eraFormats(context)
  const values = []
  for (const era of years) {
    for (const format of formats) {
      const value = formatEra(format, era)
      if (values.indexOf(value) < 0) values.push(value)
    }
  }
  return values
}

function japaneseEra(date) {
  for (const era of eras) {
    if (date >= era.start) {
      return eraYear(era, date.getFullYear())
    }
  }
  return null
}

// Every era the year has days of, the newer first
function erasOfYear(year) {
  return eras.filter(function(era, index) {
    const next = eras[index - 1]
    return year >= era.start.getFullYear() &&
      (!next || year <= next.start.getFullYear())
  }).map(function(era) {
    return eraYear(era, year)
  })
}

function eraYear(era, year) {
  return { name: era.name, symbol: era.symbol, year: year - era.baseYear }
}

function eraFormats(context) {
  const configured = (context.settings || {}).eraFormats
  const formats = Array.isArray(configured)
    ? configured.filter(isEraFormat)
    : []
  return formats.length ? formats : defaultEraFormats
}

function isEraFormat(format) {
  return typeof format === "string" && /[GA]/.test(format) && /Y/.test(format)
}

// The first year is 元年 after the name of the era, and 1 after its letter
function formatEra(format, era) {
  const template = era.year === 1 && format.includes("G")
    ? format.replace(/(^|[^Y])Y年/g, "$1元年")
    : format
  const values = {
    G: era.name,
    A: era.symbol,
    Y: String(era.year),
    YY: String(era.year).padStart(2, "0")
  }
  return template.replace(/YY|[GAY]/g, function(token) {
    return values[token]
  })
}

// An example of each usable format, for the settings
function formatPreviews(context) {
  if ((context.parameters || {}).kind !== "eraFormats") return []
  const configured = (context.settings || {}).eraFormats || defaultEraFormats
  const era = japaneseEra(new Date(context.timestamp))
  if (!era) return []
  return configured.filter(isEraFormat).map(function(format) {
    return { value: formatEra(format, era), label: format }
  })
}
