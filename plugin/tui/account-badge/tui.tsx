import { Plugin } from "@opencode/plugin/tui"
import { createSignal } from "solid-js"
import { readFileSync } from "node:fs"
import { join } from "node:path"

const CONFIG_DIR = join(
  process.env.HOME || process.env.USERPROFILE || "",
  ".config",
  "opencode",
)
const ACCOUNTS_FILE = process.env.ACCOUNTS_FILE || join(CONFIG_DIR, "opencode-accounts.json")
const POLL_MS = 2000

type PoolAccount = { email?: string; label?: string; [k: string]: unknown }

function readActiveEmail(): string {
  try {
    const data = JSON.parse(readFileSync(ACCOUNTS_FILE, "utf8"))
    const accounts: PoolAccount[] = Array.isArray(data?.accounts) ? data.accounts : []
    const account = accounts[Number(data?.activeIndex) || 0]
    return String(account?.email || account?.label || "")
  } catch {
    return ""
  }
}

// Footer badge: green circle + the active pool account's Gmail. The account
// pool is owned by the dashboard (~/.config/opencode/opencode-accounts.json),
// so switching there or in `oc accounts` updates the badge within POLL_MS.
//
// The footer is a flex row with very little room on a phone-width terminal.
// Without flexShrink={0} + wrapMode="none" the row squeezes the badge to one
// column and OpenTUI wraps the Gmail vertically (one character per line).
// Lock the badge to a single horizontal line; when space runs out the rest of
// the footer gives way instead of the account name.
export default Plugin.define({
  id: "cyberstrike.account-badge",
  setup(context) {
    const [email, setEmail] = createSignal(readActiveEmail())
    const timer = setInterval(() => setEmail(readActiveEmail()), POLL_MS)

    const Badge = () => {
      const value = email()
      if (!value) return null
      return (
        <box flexDirection="row" flexShrink={0}>
          <text fg="#22c55e" wrapMode="none">
            {"\u25cf"}
          </text>
          <text fg={context.theme.text.base} wrapMode="none">
            {" " + value}
          </text>
        </box>
      )
    }

    context.ui.slot({ append: "home.footer.status", render: () => <Badge /> })
    context.ui.slot({ append: "prompt.footer.status", render: () => <Badge /> })

    return () => clearInterval(timer)
  },
})
