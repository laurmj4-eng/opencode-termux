import { findSeverityTokens, leadingSeverity } from "./severity"

export function colorizeSeverityHtml(html: string): string {
  if (typeof DOMParser === "undefined") return html
  if (!html) return html
  if (findSeverityTokens(html).length === 0) return html

  const doc = new DOMParser().parseFromString(html, "text/html")

  const blocks = doc.querySelectorAll("p, li, h1, h2, h3, h4, h5, h6, blockquote, td, th")
  blocks.forEach((el) => {
    if (el.hasAttribute("data-sev")) return
    const visible = el.cloneNode(true) as Element
    visible.querySelectorAll("code, pre, script, style").forEach((node) => node.remove())
    const tier = leadingSeverity((visible.textContent ?? "").trim())
    if (!tier) return
    el.classList.add("sev-block", `sev-${tier}`)
    el.setAttribute("data-sev", tier)
  })

  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
  const textNodes: Text[] = []
  let current: Node | null = walker.nextNode()
  while (current) {
    textNodes.push(current as Text)
    current = walker.nextNode()
  }

  for (const node of textNodes) {
    const parent = node.parentElement
    if (parent && parent.closest("code, pre, a, script, style, textarea")) continue
    const value = node.nodeValue ?? ""
    const tokens = findSeverityTokens(value)
    if (tokens.length === 0) continue
    const frag = doc.createDocumentFragment()
    let cursor = 0
    for (const token of tokens) {
      if (token.start > cursor) {
        frag.appendChild(doc.createTextNode(value.slice(cursor, token.start)))
      }
      const span = doc.createElement("span")
      span.className = `sev-token sev-${token.tier}`
      span.setAttribute("data-sev", token.tier)
      span.textContent = value.slice(token.start, token.end)
      frag.appendChild(span)
      cursor = token.end
    }
    if (cursor < value.length) {
      frag.appendChild(doc.createTextNode(value.slice(cursor)))
    }
    node.parentNode?.replaceChild(frag, node)
  }

  return doc.body.innerHTML
}
