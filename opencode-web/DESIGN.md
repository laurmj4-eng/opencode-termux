# opencode-web design system

## Visual direction

A dark-first, terminal-adjacent workspace. Near-black layered surfaces, one saturated signal color (chartreuse) used sparingly for primary actions, focus, and live state, plus four muted semantic hues (info blue, warn amber, danger red, success green) that appear only as status. Typography is system UI with monospace reserved for code, tool I/O, and stats. Hairline borders instead of shadows for structure; shadows appear only on overlay panels. Light theme is a warm paper variant of the same system, switched via `data-theme="light"` on the root.

## Tokens

Source of truth: `src/styles/tokens.css`. Dark values below; light theme overrides each one.

### Surfaces and lines

| Token | Dark value | Use |
| --- | --- | --- |
| `--bg-0` | `#08090a` | page background |
| `--bg-1` | `#0a0c0e` | sidebar and rail background |
| `--bg-2` | `#0f1215` | cards, composer, popovers |
| `--bg-3` | `#15191d` | inset blocks, kbd, code |
| `--bg-hover` | `#1a1f24` | hover state |
| `--bg-active` | `#20262c` | pressed/selected state |
| `--line` | `rgba(255,255,255,0.07)` | hairline borders |
| `--line-strong` | `rgba(255,255,255,0.13)` | emphasized borders, scrollbar thumb |

### Text

| Token | Dark value | Use |
| --- | --- | --- |
| `--text-1` | `#e9ece7` | primary text |
| `--text-2` | `#a3aaa3` | secondary text, labels |
| `--text-3` | `#6c736c` | muted meta, timestamps |
| `--text-inverse` | `#0a0c08` | text on signal fills |

### Signal and semantics

| Token | Dark value | Use |
| --- | --- | --- |
| `--signal` | `#d9ff5b` | primary accent, focus ring, caret, live dot |
| `--signal-strong` | `#e7ff92` | hover on signal |
| `--signal-dim` | `rgba(217,255,91,0.13)` | signal tint fills, selection |
| `--signal-line` | `rgba(217,255,91,0.34)` | signal borders |
| `--info` / `--info-dim` | `#8fb7ff` / `rgba(143,183,255,0.12)` | links, informational |
| `--warn` / `--warn-dim` | `#ffc46b` / `rgba(255,196,107,0.12)` | retry, permission notices |
| `--danger` / `--danger-dim` | `#ff7a7a` / `rgba(255,122,122,0.12)` | errors, failed status |
| `--success` / `--success-dim` | `#7be0a8` / `rgba(123,224,168,0.12)` | completed states |

Light theme swaps to: `--bg-0 #f4f5ef`, `--bg-2 #ffffff`, `--text-1 #14170f`, `--signal #3f6b00`, `--info #1f5cb8`, `--warn #94600a`, `--danger #b42323`, `--success #1d7a4a`, with matching dim/line values in the same file.

### Typography

| Token | Value |
| --- | --- |
| `--font-ui` | `ui-sans-serif, -apple-system, "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif` |
| `--font-mono` | `ui-monospace, "Cascadia Code", "SFMono-Regular", Consolas, "Liberation Mono", monospace` |

Base body is 14px with 1.5 line height. Monospace is used for tool input/output, kbd hints, stats values, and code. `kbd` is 10px with a 1px border and 2px bottom border.

### Spacing and radii

No spacing scale tokens; components use direct pixel values in `app.css` in multiples of 4 (4, 8, 10, 12, 16, 24). Radii:

| Token | Value | Use |
| --- | --- | --- |
| `--radius-1` | `6px` | chips, small buttons, inputs |
| `--radius-2` | `10px` | cards, tool call panels, notices |
| `--radius-3` | `14px` | composer shell, large popovers |

### Layout dimensions

| Token | Value | Use |
| --- | --- | --- |
| `--topbar-h` | `52px` (48px at 820px and below) | top bar height |
| `--sidebar-w` | `292px` (268px at 1240px and below) | session sidebar |
| `--rail-w` | `324px` (296px at 1240px and below) | context rail |
| `--chat-max` | `848px` | max width of the chat column |

### Motion

| Token | Value |
| --- | --- |
| `--ease-out` | `cubic-bezier(0.16, 1, 0.3, 1)` |
| `--ease-linear` | `linear` |
| `--dur-1` | `120ms` (hovers, small state changes) |
| `--dur-2` | `200ms` (panel slides, popovers) |
| `--dur-3` | `320ms` (large surface transitions) |

Rules: animate opacity and transform only. Panel overlays slide in with `--ease-out` at `--dur-2`. Spinners and equalizer bars loop on linear timing. `prefers-reduced-motion: reduce` collapses every animation and transition to 1ms and disables smooth scroll; the scrim entrance animation is gated behind `prefers-reduced-motion: no-preference`.

## Component inventory

- **TopBar** (`TopBar.tsx`): brand mark, session crumb with agent and slug, connection pill with state dot, optional FPS meter, model picker trigger, sidebar and rail toggles with `aria-pressed`.
- **Sidebar** (`Sidebar.tsx`): new session button with `Ctrl K` hint, session filter input, sessions grouped by day (Today, Yesterday, Previous 7 days, Older) with relative timestamps, agent label, and child marker; MCP dock at the bottom.
- **McpPanel** (`McpPanel.tsx`): status groups (Connected, Needs auth, Failed, Disabled), per-server filter, refresh button, connect/disconnect/authorize actions with busy spinner, error text on failed rows.
- **ChatView** (`ChatView.tsx`): scroll container with stick-to-bottom logic, jump-to-latest button, message list, retry notice, permission notices, error notice, start screen when empty, composer dock.
- **Message** (`Message.tsx`): memoized row. User messages render as a right-aligned bubble with clock. Assistant messages render a header (agent mark, agent name, provider/model, clock, copy button), then parts in order: reasoning blocks, tool cards, step rails, text. Finished text renders as sanitized markdown (marked plus DOMPurify, links forced to `target=_blank` with `noreferrer noopener`); the streaming tail renders as plain text with a caret. Footer shows tokens, thinking tokens, cost, finish reason, duration.
- **ReasoningBlock** (`ReasoningBlock.tsx`): collapsible section, "Thinking" with equalizer animation while streaming, "Thought" when done, elapsed time and char count, auto-collapse on stream end, fade mask on long or streaming bodies.
- **ToolCallCard** (`ToolCallCard.tsx`): status glyph (spinner, check, x, dot), tool icon by name, one-line summary, elapsed time, expandable input/output panels with copy buttons, 20k character truncation.
- **TodoPanel** (`TodoPanel.tsx`): progress bar (`role=progressbar`) with scaleX fill, rows grouped by status with priority dots and status icons, empty state text, retry footer.
- **Composer** (`Composer.tsx`): auto-growing textarea (max 220px), slash command menu (`role=listbox`, arrow/enter/tab/escape navigation), model and agent chips, token estimate or command count, send button or stop button while busy.
- **ModelPicker** (`ModelPicker.tsx`): searchable popover listbox grouped by provider, opencode provider first, free badge on models whose id matches /free/i, full keyboard navigation, focus return to trigger on close.
- **StartScreen** (`StartScreen.tsx`): heading, three starter prompt cards (trace a bug, ship a feature, audit performance), recent sessions list, connection facts panel (agent, command count, agent count).
- **Rail** (`Rail.tsx`): session stats grid (tokens, cost, elapsed, plan progress), model and directory readout, TodoPanel, runtime section (stream state, MCP up counts, model/agent/command counts), display switches (show reasoning, auto-collapse, FPS meter, light theme), shortcut reference.

## Responsive breakpoints

Defined in `app.css`. There is no 780px breakpoint in the current source.

| Breakpoint | Behavior |
| --- | --- |
| `max-width: 1240px` | rail narrows to 296px, sidebar to 268px |
| `max-width: 1120px` | rail becomes a fixed right overlay (min(360px, 92vw)) with slide-in animation; shell drops to two columns; scrim becomes active |
| `max-width: 820px` | top bar drops to 48px, brand copy and crumb sub hide, connection label collapses to dot only, sidebar becomes a fixed left overlay (min(300px, 88vw)), shell becomes single column, chat padding tightens |

On load, `App.tsx` auto-closes the rail at widths of 1120px or less and the sidebar at 820px or less. The scrim (z-index 29) closes both panels on click.

## Accessibility

- Global `:focus-visible` outline: 2px `--signal`, 2px offset.
- All icon-only buttons carry `aria-label` (panel toggles, copy, send, stop, refresh, scroll to latest, close panels).
- Toggles use `role="switch"` with `aria-checked`; the model picker and slash menu use `role="listbox"` with `role="option"` and `aria-selected`; the todo progress bar uses `role="progressbar"` with value attributes.
- Active session row sets `aria-current="true"`; streaming assistant message sets `aria-busy`; MCP count is `aria-live="polite"`; error notices use `role="alert"`.
- Reasoning and tool cards are sections with `aria-expanded` headers and `aria-label` describing state.
- `prefers-reduced-motion` is fully honored (see Motion).
- Color contrast: text tiers and semantic hues were chosen for the dark background; signal is never the only carrier of meaning (status always pairs color with a glyph or label).

## Performance rules

- **rAF-batched store.** `store.ts` coalesces all mutations and notifies subscribers at most once per animation frame (`requestAnimationFrame`, with a 16ms `setTimeout` fallback in non-DOM environments). SSE deltas never trigger synchronous React renders.
- **Delta buffering.** Text deltas for parts whose message has not arrived yet are buffered in a map pruned to 60 seconds and 500 entries, then merged when the part arrives, so out-of-order streams do not lose text.
- **Memoized rows.** `Message` is wrapped in `memo` with a custom comparator: a row re-renders only if its message object identity, streaming flag, or display options change; a streaming row also re-renders on stream version bumps. Non-streaming rows stay inert during updates elsewhere in the transcript.
- **Plain text while streaming.** The streaming text tail renders as a raw string with a caret. Markdown parsing (marked) and sanitization (DOMPurify) run only once per finished text part, memoized on the text content.
- **Scroll cost control.** The scroll listener is passive; stick-to-bottom writes `scrollTop` only when already near the bottom (140px threshold).
- **Dependency optimization.** `lucide-react` is excluded from Vite's dep optimizer (its zero-byte source maps break it); icons are tree-shaken per import.
- **Static serving.** Hashed `/assets/*` responses are `Cache-Control: public,max-age=31536000,immutable`; `index.html` and SPA fallbacks are `no-store`. The proxy forces `accept-encoding: identity` upstream and disables buffering for SSE.
