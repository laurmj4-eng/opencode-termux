// DuckDuckGo HTML search backend (keyless).
// Parses https://html.duckduckgo.com/html/ result pages.

const UA =
  "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

const ENTITIES = {
  amp: "&",
  lt: "<",
  gt: ">",
  quot: '"',
  apos: "'",
  nbsp: " ",
  ndash: "-",
  mdash: "-",
  hellip: "...",
  rsquo: "'",
  lsquo: "'",
  ldquo: '"',
  rdquo: '"',
}

export function decodeEntities(input) {
  return String(input)
    .replace(/&#x([0-9a-f]+);/gi, (_, hex) => {
      try {
        return String.fromCodePoint(parseInt(hex, 16))
      } catch {
        return ""
      }
    })
    .replace(/&#(\d+);/g, (_, dec) => {
      try {
        return String.fromCodePoint(Number(dec))
      } catch {
        return ""
      }
    })
    .replace(/&([a-z]+);/gi, (m, name) => ENTITIES[name.toLowerCase()] ?? m)
}

export function stripTags(input) {
  return decodeEntities(String(input).replace(/<[^>]*>/g, " "))
    .replace(/\s+/g, " ")
    .trim()
}

function realUrl(href) {
  if (!href) return ""
  let h = decodeEntities(href)
  if (h.startsWith("//")) h = "https:" + h
  try {
    const u = new URL(h)
    const target = u.searchParams.get("uddg")
    if (target) return decodeURIComponent(target)
    return u.toString()
  } catch {
    return h
  }
}

export function parseResults(html, limit = 10) {
  const out = []
  const parts = String(html).split(/<div class="result results_links/)
  for (let i = 1; i < parts.length && out.length < limit; i++) {
    const block = parts[i]
    const link = block.match(
      /<a[^>]*class="result__a"[^>]*href="([^"]*)"[^>]*>([\s\S]*?)<\/a>/i,
    )
    if (!link) continue
    const url = realUrl(link[1])
    if (!url || !/^https?:\/\//i.test(url)) continue
    const title = stripTags(link[2])
    if (!title) continue
    const snippet = block.match(
      /<a[^>]*class="result__snippet"[^>]*>([\s\S]*?)<\/a>/i,
    )
    const content = snippet ? stripTags(snippet[1]) : ""
    out.push({ url, title, content, time: {} })
  }
  return out
}

export async function ddgSearch(query, signal, opts = {}) {
  const endpoint =
    opts.endpoint || "https://html.duckduckgo.com/html/?q=" + encodeURIComponent(query)
  const res = await fetch(endpoint, {
    method: "GET",
    signal,
    headers: {
      "User-Agent": UA,
      Accept: "text/html,application/xhtml+xml",
      "Accept-Language": "en-US,en;q=0.9",
    },
  })
  if (!res.ok) throw new Error(`DuckDuckGo returned HTTP ${res.status}`)
  const html = await res.text()
  if (/anomaly-modal|challenge-form|captcha/i.test(html) && !/result__a/.test(html)) {
    throw new Error("DuckDuckGo returned a bot challenge page")
  }
  const results = parseResults(html, opts.limit ?? 10)
  if (results.length === 0) throw new Error("DuckDuckGo returned no parseable results")
  return results
}
