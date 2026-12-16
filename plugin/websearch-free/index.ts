// Free, keyless websearch provider for OpenCode.
//
// Hosted search providers need API keys or credits (Exa/Tavily/OpenCode
// Console -> 401/402 on this install). This server plugin registers
// DuckDuckGo's HTML endpoint as a provider named "duckduckgo".
//
// Install (auto-loaded, no config entry needed):
//   ~/.config/opencode/plugins/websearch-free/{index.ts,ddg.mjs}
// Select it in opencode.jsonc:
//   "websearch": { "provider": "duckduckgo" }
// Disable: remove that directory or set "websearch": false.
//
// Debug: WEBSEARCH_FREE_DEBUG=1 writes provider/query lines to plugin.log.

import { appendFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

import { Plugin } from "@opencode/plugin"
import { ddgSearch } from "./ddg.mjs"

const DEBUG = process.env.WEBSEARCH_FREE_DEBUG === "1"
let logFile: string | undefined
try {
  logFile = join(dirname(fileURLToPath(import.meta.url)), "plugin.log")
} catch {}

function log(line: string) {
  if (!DEBUG || !logFile) return
  try {
    appendFileSync(logFile, `${new Date().toISOString()} ${line}\n`)
  } catch {}
}

export default Plugin.define({
  id: "cyberstrike.websearch-free",
  async setup(ctx) {
    try {
      if (!ctx.websearch?.transform) {
        console.warn("[websearch-free] ctx.websearch.transform unavailable; plugin inactive")
        return
      }

      await ctx.websearch.transform((editor) => {
        editor.add({
          id: "duckduckgo",
          name: "DuckDuckGo (free, keyless)",
          execute: async ({ query }: { query: string }, { signal }: { signal?: AbortSignal }) => {
            const results = await ddgSearch(query, signal)
            log(`query=${query} results=${results.length}`)
            return results
          },
        })
        editor.default.set("duckduckgo")
      })
      log("duckduckgo provider registered")
    } catch (err) {
      console.warn(`[websearch-free] setup failed: ${(err as Error)?.message || String(err)}`)
    }
  },
})
