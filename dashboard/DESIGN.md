# OpenCode Key Console Design System

## 1. Atmosphere & Identity

A quiet control room for credentials. The interface should feel like a well-kept terminal:
dark, precise, unhurried. The signature is the hairline grid — one-pixel rules and a faint
dot field instead of boxes and shadows. Data is set in monospace and aligned in columns;
prose is plain and short. Nothing glows except the one mint accent, and only where the
operator can act.

## 2. Color

### Palette

| Role | Token | Light | Dark | Usage |
|------|-------|-------|------|-------|
| Surface/primary | `--bg` | `#f6f7f4` | `#08090b` | Page background |
| Surface/secondary | `--surface` | `#ffffff` | `#0e1013` | Panels, key rows |
| Surface/elevated | `--surface-2` | `#f0f2ee` | `#14171c` | Inputs, modal |
| Surface/hover | `--surface-3` | `#e9ece6` | `#191d23` | Row hover, chips |
| Text/primary | `--text` | `#14171a` | `#e8ebef` | Headlines, body |
| Text/secondary | `--text-2` | `#4d555e` | `#a4adba` | Metadata |
| Text/tertiary | `--text-3` | `#6f7780` | `#7c8794` | Labels, hints |
| Text/quaternary | `--text-4` | `#9aa1a8` | `#58616c` | Disabled, placeholders |
| Border/default | `--line` | `#e2e5df` | `#20252c` | Rules, row borders |
| Border/strong | `--line-strong` | `#cfd4cb` | `#2d343d` | Hover, inputs |
| Accent/primary | `--accent` | `#0b7d4c` | `#45d483` | Actions, active key |
| Accent/soft | `--accent-soft` | `rgba(11,125,76,.09)` | `rgba(69,212,131,.10)` | Active tint, chips |
| Accent/ink | `--accent-ink` | `#ffffff` | `#05130b` | Text on accent fill |
| Status/error | `--danger` | `#b8343a` | `#ef6b6e` | Failures, dead keys |
| Status/error soft | `--danger-soft` | `rgba(184,52,58,.09)` | `rgba(239,107,110,.10)` | Error banners |
| Status/warning | `--warn` | `#8f6414` | `#dfa155` | Cooldown, caution |
| Status/warning soft | `--warn-soft` | `rgba(143,100,20,.10)` | `rgba(223,161,85,.10)` | Warning tint |

### Rules

- One accent only. Mint means "interactive" or "selected" — never decoration.
- No pure black or pure white surfaces. Every neutral is tinted slightly green-grey.
- Never introduce a color outside this table; extend the table first.

## 3. Typography

### Scale

| Level | Size | Weight | Line height | Tracking | Usage |
|-------|------|--------|-------------|----------|-------|
| Display | `clamp(2rem, 5vw, 2.75rem)` | 650 | 1.05 | `-0.035em` | Page title |
| H2 | `1.0625rem` | 600 | 1.3 | `-0.01em` | Section titles |
| H3 | `.9375rem` | 600 | 1.35 | `0` | Empty-state title |
| Body | `.9375rem` | 400 | 1.55 | `0` | Prose, lede |
| Body/sm | `.8125rem` | 400 | 1.5 | `0` | Secondary copy |
| Data | `.8125rem` | 500 | 1.4 | `0` | Emails, key values (mono) |
| Caption | `.6875rem` | 500 | 1.4 | `0.08em` | Metric labels (mono, uppercase) |
| Overline | `.625rem` | 600 | 1.3 | `0.16em` | Section kickers (mono, uppercase) |

### Font Stack

- Sans: `"Geist", "Inter", -apple-system, "Segoe UI", Roboto, "Helvetica Neue", Arial, sans-serif`
- Mono: `"JetBrains Mono", "SF Mono", ui-monospace, Menlo, Consolas, "Liberation Mono", monospace`
- Serif: none.

### Rules

- Max two families. No external font requests: the dashboard must render offline.
- All numerals in metrics and key rows use `font-variant-numeric: tabular-nums`.
- Labels are uppercase mono; never uppercase body copy.

## 4. Spacing & Layout

### Base Unit

All spacing derives from a base of **4px**.

| Token | Value | Usage |
|-------|-------|-------|
| `--space-1` | 4px | Icon-to-label |
| `--space-2` | 8px | Inline groups, tag padding |
| `--space-3` | 12px | Grid gaps, compact padding |
| `--space-4` | 16px | Row padding, input padding |
| `--space-5` | 20px | Panel padding |
| `--space-6` | 24px | Card padding, section gaps |
| `--space-8` | 32px | Section separation |
| `--space-12` | 48px | Page-head rhythm |
| `--space-16` | 64px | Page bottom breathing room |

### Grid

- Max content width: `1080px`, 16px gutters at mobile, 24px at desktop.
- Metrics: one bordered strip, four columns divided by hairlines; 2×2 under 720px.
- Key rows: `2.25rem | minmax(0, 1fr) | auto`; actions drop below the data under 760px.
- Breakpoints: `640px`, `760px`, `1024px`.

### Rules

- No magic numbers. Every spacing value maps to a token.
- Asymmetry is deliberate: the page head is left-aligned, the metric strip full-width,
  the key pool column constrained. Do not center everything.

## 5. Components

### Metric Strip

- **Structure**: `<section class="metrics">` containing four `.metric` cells.
- **Variants**: default; muted value when data is unavailable.
- **Spacing**: `--space-4` / `--space-5`.
- **States**: loading (`-`), populated.
- **Accessibility**: `aria-label="Pool summary"`, values readable in DOM order.
- **Motion**: none.

### Key Row

- **Structure**: `.key-card` → index chip, `.key-main` (email + status tags, masked key,
  metadata), `.key-actions`.
- **Variants**: default, `.active` (accent edge + soft tint), `.disabled` (dimmed),
  skeleton (`.sk` placeholders).
- **Spacing**: `--space-3` / `--space-4`; radius `--radius-m`.
- **States**: default, hover (border + 1px lift), focus-visible (accent ring), active,
  disabled, loading, empty, filtered-empty.
- **Accessibility**: real `<article>` per key; buttons are `<button>`; status conveyed by
  text as well as color.
- **Motion**: border/background 180ms; transform 180ms; disabled under reduced motion.

### Button

- **Structure**: `<button class="btn">`.
- **Variants**: `.btn-primary` (accent fill), ghost (default), `.btn-active` (disabled
  selected state), `.btn-danger`, `.btn-warn`, `.btn-sm`.
- **States**: hover (border/text shift), active (1px press), focus-visible ring,
  disabled (opacity, no pointer).
- **Accessibility**: minimum 32px tall, 4.5:1 text contrast.

### Panel

- **Structure**: `.panel` with `.panel-head` + content.
- **Variants**: recovery panel (status dot + definition list).
- **Spacing**: `--space-5`.
- **States**: idle / warning / error tones via `[data-tone]`.

### Toast

- **Structure**: `#toastContainer` fixed bottom-right, one `.toast` per message.
- **Variants**: success, error, info; 2px left border.
- **Motion**: enter translateY + fade, exit fade; auto-dismiss 3s.

### Modal

- **Structure**: overlay + `role="dialog"` card with labelled fields.
- **States**: open, closed, invalid field, submit disabled while pending.
- **Accessibility**: Escape closes, backdrop click closes, focus moves to first field.
- **Depth**: one elevated surface (`--shadow-lg`), used only here.

## 6. Motion & Interaction

### Timing

| Type | Duration | Easing | Usage |
|------|----------|--------|-------|
| Micro | 120ms | ease-out | Button press, tag hover |
| Standard | 180ms | ease | Row hover, border shifts |
| Emphasis | 240ms | cubic-bezier(0.2, 0.8, 0.2, 1) | Modal and toast entry |

### Rules

- Only `transform` and `opacity` are animated; colors may transition.
- Every interactive element has hover, active, and focus-visible states.
- `prefers-reduced-motion: reduce` disables non-essential animation and transitions.
- No autoplay motion, no parallax; the dashboard is a tool, not a showreel.

## 7. Depth & Surface

### Strategy

**Borders-only.** Depth is one-pixel hairlines plus tonal surface shifts. No resting
shadows. The single exception is the modal, which lifts with one large tinted shadow
because it must sit above the page.

| Type | Value | Usage |
|------|-------|-------|
| Default | `1px solid var(--line)` | Panels, rows, metric strip |
| Strong | `1px solid var(--line-strong)` | Hover, inputs, modal edge |
| Accent edge | `2px` accent bar | Selected key row |

Background texture: a fixed 26px dot grid at 2% opacity, masked to fade below the fold.
It is part of the surface system, not an image asset.
