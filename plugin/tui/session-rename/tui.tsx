// session-rename: makes `/rename` a global slash command.
//
// Why this exists: OpenCode 2.3.x ships `session.rename` with
// `slash: { name: "rename", arguments: true }` inside the *session* screen
// keymap layer only. On the home screen that layer is not active, so typing
// `/rename Some title` is submitted to the model as an ordinary user prompt
// (observed: "user '/rename home-title'") instead of renaming anything.
//
// This plugin registers a `mode: "global"` slash command with the same name:
//   - inside a session: rename that session (argument or pre-filled dialog);
//   - on home: pick one of the recent root sessions, then rename it.
//
// The rename itself is the documented V2 call `client.session.update`, the
// same operation the built-in dialog uses. No model turn, no prompt leak.

import { Plugin } from "@opencode/plugin/tui"

const MAX_TITLE = 200
const MAX_OPTIONS = 50

function clean(value: string | undefined | null): string {
  return String(value ?? "").replace(/\s+/g, " ").trim().slice(0, MAX_TITLE)
}

export default Plugin.define({
  id: "cyberstrike.session-rename",
  setup(context) {
    const ui = context.ui

    async function apply(sessionID: string, seed: string | undefined, knownTitle?: string) {
      const current = clean(knownTitle ?? context.data.session.get(sessionID)?.title)
      let title = clean(seed)
      if (!title) {
        title = clean(
          await ui.dialog.prompt({
            title: "Rename session",
            // Never pre-fill the input with the current title: pressing Enter
            // unchanged used to hit `title === current` and return silently,
            // and typing appended to the old title instead of replacing it.
            description: current
              ? `Current title: ${current}`
              : "This session has no title yet",
            placeholder: current || "Session title",
          }),
        )
        if (!title) {
          ui.toast.show({
            title: "Rename",
            message: "No title entered",
            variant: "warning",
          })
          return
        }
      }
      if (title === current) {
        ui.toast.show({
          title: "Rename",
          message: "Title unchanged",
          variant: "info",
        })
        return
      }
      try {
        await context.client.session.update({ sessionID, title })
        context.data.session.invalidate(sessionID)
        ui.toast.show({ title: "Renamed", message: title, variant: "success" })
      } catch (error) {
        ui.toast.show({
          title: "Rename failed",
          message: error instanceof Error ? error.message : String(error),
          variant: "error",
          duration: 5000,
        })
      }
    }

    async function recent(): Promise<any[]> {
      // Prefer the TUI cache: the HTTP list call can take many seconds while
      // the server is busy with a turn, which made `/rename` look dead.
      let list: any[] = context.data.session.list()
      if (list.length === 0) {
        try {
          const response: any = await context.client.session.list({ limit: MAX_OPTIONS })
          list = Array.isArray(response?.data)
            ? response.data
            : Array.isArray(response)
              ? response
              : []
        } catch {
          // Leave the list empty; the caller shows a toast.
        }
      }
      return list
        .filter((info) => !info?.parentID)
        .toSorted(
          (left, right) => (right?.time?.updated ?? 0) - (left?.time?.updated ?? 0),
        )
        .slice(0, MAX_OPTIONS)
    }

    async function pick(): Promise<any | undefined> {
      const sessions = await recent()
      if (sessions.length === 0) {
        ui.toast.show({
          title: "Rename",
          message: "No sessions to rename yet",
          variant: "warning",
        })
        return undefined
      }
      const id = await ui.dialog.select({
        title: "Rename which session?",
        placeholder: "Search sessions",
        current: sessions[0].id,
        options: sessions.map((info) => ({
          title: clean(info.title) || "(untitled)",
          value: info.id,
          description: info.id,
        })),
      })
      return sessions.find((info) => info.id === id)
    }

    context.keymap.layer(() => ({
      mode: "global",
      priority: 10,
      commands: [
        {
          id: "cyberstrike.session.rename",
          title: "Rename session",
          description: "Rename the current session, or pick one from the home screen",
          group: "Session",
          slash: { name: "rename", arguments: true },
          run: async (input) => {
            try {
              const route = ui.router.current()
              if (route.type === "session") {
                await apply(route.sessionID, input)
                return
              }
              const session = await pick()
              if (!session) return
              await apply(session.id, input, session.title)
            } catch (error) {
              ui.toast.show({
                title: "Rename failed",
                message: error instanceof Error ? error.message : String(error),
                variant: "error",
                duration: 5000,
              })
            }
          },
        },
      ],
    }))
  },
})
