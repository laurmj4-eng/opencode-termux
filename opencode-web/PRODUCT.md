# opencode-web product brief

## Problem

opencode ships with a terminal UI. Developers who want a browser surface for the same local server have to curl the REST API or read SSE streams by hand. Long reasoning traces, tool call results, permission prompts, and todo plans are hard to follow in a raw stream, and there is no visual way to manage MCP servers or pick models per session.

opencode-web is a local web client that turns the opencode HTTP API into a chat workspace: streaming answers, visible reasoning, inspectable tool calls, and panels for the operational state of a session.

## Target user

A developer who already runs `opencode serve` on their machine and wants a browser UI next to or instead of the TUI. Single user, localhost, no accounts, no hosted deployment. The user is comfortable with npm and Node but should not need to configure anything beyond starting the two processes.

## Core workflows

- **New session.** `Ctrl+K`, the sidebar button, or sending a first prompt with no session open. The client creates the session on the server, carrying the selected model and agent, then switches to it.
- **Prompt.** Type in the composer, `Enter` to send, `Shift+Enter` for newline. Input starting with `/` opens a slash command menu sourced from `/command`; picking one runs the command on the session instead of a plain prompt. An optimistic user bubble appears immediately and is reconciled when the server echoes the message.
- **Reasoning.** Reasoning parts stream into collapsible "Thinking" blocks with elapsed time and character count. Blocks auto-collapse when the thought finishes (toggleable). A display switch hides reasoning entirely.
- **Tools.** Each tool call renders as a card with status (pending, running, completed, error), a one-line summary derived from the call input, elapsed time, and an expandable panel with the JSON input and the output or error, both copyable. Output is truncated at 20,000 characters for display.
- **Permissions.** When the agent requests permission, a warning notice appears in the transcript with the permission name and patterns and three actions: Reject, Always, Allow once. The reply posts to the session permissions endpoint.
- **Todos.** The agent's plan renders in the context rail as a progress bar plus rows grouped by status (in progress, pending, completed, cancelled) with priority dots. Updates arrive live via `todo.updated`.
- **MCP.** The sidebar dock lists MCP servers grouped by status: Connected, Needs auth, Failed, Disabled. Each row has a connect, disconnect, or authorize action; failed servers show the upstream error. A refresh button re-reads `/mcp`, and `mcp.tools.changed` events trigger a debounced refresh.
- **Model selection.** The top bar picker lists every model from `/provider`, grouped by provider, with search and keyboard navigation. The choice persists in localStorage and is sent with each prompt and new session. Sessions without an explicit model fall back to the session's own model reference.

Supporting surface: session sidebar with day grouping and text filter, context rail with token/cost/elapsed/plan stats and runtime facts, connection pill (connecting, live, retrying, offline), abort button while busy, retry notice when the provider request is being retried, error notices with dismiss, start screen with starter prompts and recent sessions, FPS meter for debugging, dark and light themes, density setting.

## Current scope

- Single user, localhost client for one opencode server at a fixed base URL (same origin via proxy, or `VITE_OPENCODE_URL`).
- Read and drive sessions: list, open, create, prompt, run commands, abort.
- Live event stream over SSE with automatic reconnect and transcript reload on recovery.
- Rendering of text, reasoning, tool, and step parts; markdown for finished assistant text only.
- Permission replies, todo display, MCP connect/disconnect, model and agent selection.
- UI settings (theme, density, reasoning visibility, panel state, FPS meter) persisted in localStorage.
- Production serving via the bundled zero-dependency `server.mjs` (static files plus API proxy).

## Non-goals

- No multi-user, auth, or hosted deployment story. The client assumes a trusted localhost server.
- No session deletion, rename, or archive UI, even though the store handles `session.deleted` events.
- No file tree, diff viewer, or git integration. Session summary stats are shown as numbers only.
- No attachment or image upload in the composer.
- No mobile-native layout; the app is responsive down to phone widths but is designed for desktop.
- No offline mode or local persistence of transcripts. Everything lives on the opencode server.
- No support for multiple simultaneous opencode servers or switching base URL at runtime from the UI.
