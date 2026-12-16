# opencode-web

A custom React 19 + Vite client for a local opencode server. It streams assistant output and reasoning live over SSE, renders tool calls, and gives you panels for sessions, todos, permission prompts, MCP servers, and model selection. No backend of its own: the browser talks to the opencode HTTP API, either through the Vite dev proxy or through the bundled zero-dependency Node server.

## Requirements

- Node 20 or newer, npm
- An opencode server listening at `http://127.0.0.1:4096` (start it with `opencode serve`)

## Install

```
npm install
```

## Dev

```
npm run dev
```

Vite serves the app at http://127.0.0.1:5173 (strict port, host 127.0.0.1) and proxies all opencode API prefixes to `http://127.0.0.1:4096`, including `/session`, `/event`, `/mcp`, `/agent`, `/command`, `/provider`, plus `/config`, `/file`, `/find`, `/permission`, `/question`, `/tui` and the rest of the prefix list in `vite.config.ts`. SSE responses pass through untouched.

## Build

```
npm run build
```

Runs `tsc --noEmit` then `vite build`, output in `dist/`.

## Serve

```
node server.mjs
```

`server.mjs` is a zero-dependency static file and reverse proxy server built on `node:http` and `node:https`. It serves `./dist`, falls back to `index.html` for SPA routes, proxies the same backend prefixes as Vite (with SSE-friendly headers), exposes `/healthz` (reports `upstreamOk`), caches hashed `/assets/*` as immutable, and rejects path traversal.

Options: `PORT` env or `--port` (default 4173), `HOST`/`--host` (default 127.0.0.1), `UPSTREAM`/`--upstream` (default `http://127.0.0.1:4096`), `ROOT`/`--root` (default `./dist`). Self test: `node server.mjs --selftest` runs an in-memory check suite and prints `SELFTEST OK` or `SELFTEST FAILED`.

## Env

- `VITE_OPENCODE_URL`: set at build or dev time to point the client at a non-default API base (for example a different port or host). At runtime the client also honors `globalThis.__OPENCODE_BASE__` if it is set. Empty means same-origin, which is what the Vite proxy and `server.mjs` expect.

## Tests

Scripts live in `scripts/`. Run each with `node scripts/<name>.mjs` from this directory.

| Command | Needs Vite dev server (5173) | Needs opencode server (4096) |
| --- | --- | --- |
| `node scripts/store-test.mjs` | no | no |
| `node scripts/a11y-test.mjs` | yes | recommended |
| `node scripts/visual-test.mjs` | yes | recommended |
| `node scripts/live-test.mjs` | no | yes |

- `store-test.mjs` bundles `src/lib/store.ts` with esbuild and runs it against a mocked API and event stream. No servers involved.
- `a11y-test.mjs` drives Chromium via Playwright against `http://127.0.0.1:5173` and checks accessible names, model picker ARIA state, and keyboard behavior. Playwright is resolved from the parent workspace. The model picker checks only pass when `/provider` returns models, so have the opencode server running.
- `visual-test.mjs` drives Chromium at five viewports (1440, 1120, 820, 800, 390 wide) and checks layout, overflow, and panel collapse. It renders fine without the backend but is most meaningful with one.
- `live-test.mjs` creates a real session on the opencode server, subscribes to `/event`, prompts `17 * 23`, and asserts streamed text deltas, a reasoning part, an assistant text part, and `session.idle`.

## Architecture

```
src/
  main.tsx            entry: builds api + stream + store, mounts App
  App.tsx             layout shell, keyboard shortcuts, model selection state
  lib/
    api.ts            fetch client for the opencode REST API (30s timeout, ApiError)
    sse.ts            fetch-based SSE reader with reconnect backoff (600ms to 8s, jittered)
    store.ts          framework-agnostic chat store: event handling, rAF-batched snapshots
    types.ts          domain types (sessions, messages, parts, providers, permissions, todos)
    format.ts         time, token, cost, duration formatting helpers
  hooks/useChat.ts    useSyncExternalStore binding and optional FPS meter
  components/         TopBar, Sidebar, ChatView, Message, Composer, ModelPicker,
                      ReasoningBlock, ToolCallCard, TodoPanel, McpPanel, StartScreen, Rail
  styles/             tokens.css (design tokens), app.css (layout and components)
server.mjs            production static + proxy server (see Serve)
scripts/              store-test.mjs, a11y-test.mjs, visual-test.mjs, live-test.mjs
```

How data flows: `main.tsx` creates an `ApiClient`, an `EventStream`, and a `ChatStore`. The store loads sessions, MCP status, agents, commands, and providers over REST, then subscribes to `/event` (SSE). Incoming events (`message.updated`, `message.part.delta`, `session.status`, `todo.updated`, `permission.asked`, `mcp.tools.changed`, and others) mutate the store; notifications to React are batched per animation frame. Sending a prompt posts to `/session/:id/prompt_async` and renders an optimistic local user message (id prefix `local_`) that is replaced when the server echoes the real message.

Keyboard shortcuts: `Ctrl+K` new session, `Alt+B` toggle sidebar, `Alt+R` toggle context rail, `Enter` send, `Shift+Enter` newline.

## Troubleshooting

- **Server not reachable.** The app shows a connecting spinner, then an error notice with the fetch failure. Confirm `opencode serve` is running on `127.0.0.1:4096`. If you use `server.mjs`, open `/healthz`: it returns `upstreamOk: true` only when the upstream answered. A 502 with `upstream unavailable` from the proxy means the same thing.
- **Model picker empty or stuck on "Select model".** The picker is populated from `/provider`. If the list is empty, the opencode server has no authenticated providers; check provider API keys in the opencode config and restart the server. The picker only shows models the server reports.
- **MCP auth.** Servers are grouped by status: Connected, Needs auth, Failed, Disabled. A server in "Needs auth" needs OAuth or a token on the opencode side; click Authorize, which calls `/mcp/<name>/connect`, and refresh if it stays stuck. Failed servers show the upstream error text next to the name.
- **Stale session or missing messages.** The connection pill in the top bar shows `live`, `retrying`, or `offline`. If the SSE stream drops, the client retries with backoff and reloads the transcript when the stream is live again. If you sent a prompt while the stream was down, a delayed reload after the POST refreshes messages. If a session still looks stale, switch sessions and back, or reload the page; the store refetches the last 200 messages on session open.
