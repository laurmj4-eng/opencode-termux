# Material 3 Expressive — quick reference

Condensed from [abhixv/google-m3-expressive-design-skill](https://github.com/abhixv/google-m3-expressive-design-skill)
(`skills/m3-expressive/SKILL.md`, MIT). Official values come from m3.material.io; this is a
quick reference, not a replacement for the full upstream token/component references.

M3 Expressive is an **evolution of Material 3** (M3 is not deprecated, it is not "M4").
Its design tactics are **containment, size, shape, color, typography**, plus **motion** and
component flexibility. Every expressive choice must answer one question: **does this guide
attention to what matters on this screen?** If not, it is noise.

## Source contract

State values with their origin. If a value is not published by M3, write two labelled parts:

> **From M3:** button label uses `label large` (14sp / 20sp / 0.1sp tracking, Medium).
> **Design decision (not in M3):** 12dp gap between the two action buttons.

Never invent a plausible-sounding token, timing, or measurement and present it as official M3.
M3 publishes **no** stagger values, **no** per-component choreography timings, and **no**
reduce-motion scheme-swap rule — those are always design decisions.

## Quick reference

| Decision | Answer |
|---|---|
| Motion scheme | **Expressive** for most products, hero moments, key interactions. **Standard** only for utilitarian products. |
| Spring type | Moves/rotates/resizes/re-corners → **spatial** (bounces). Color/opacity → **effects** (never overshoots). |
| Spring speed | **Default** for most. Fast = small components. Slow = full-screen. |
| Corner radius | 10-step scale: 0 / 4 / 8 / 12 / 16 / **20** / 28 / **32** / **48** / full. Bold = new in Expressive. |
| Nested radii | `inner = outer − padding`. Never reuse the parent's radius. |
| Emphasized type | Swap `md.sys.typescale.X` → `md.sys.typescale.emphasized.X`. Same size, heavier weight. Not on by default. |
| Where emphasized goes | Selection, actions, headlines, editorial; badges, primary buttons, extended FAB, selected list/menu items. |
| Accent role | **Primary** = most important. **Secondary** = no immediate attention. **Tertiary** = small elements needing special emphasis. |
| Region colors | Body = `surface`. Navigation = `surface container`. Same roles at every breakpoint. |
| Text color | `on surface` (or `on surface variant`). Links = `primary`, underlined. |
| Contrast | 3:1 large text, 4.5:1 small text. Roles guarantee 3:1 pairs. |
| Abstract shapes | Decorative and image elements only. **Never** on text-heavy containers. Use sparingly. |
| Hero moments | **One or two per product.** More is overwhelming. |

## The seven expressive tactics

1. **Use a variety of shapes** — mix round and square for tension; break the surrounding shape
   style to draw attention. Small shapes make essential actions look unimportant.
2. **Apply rich and nuanced colors** — mix primary/secondary/tertiary on key elements; build
   hierarchy with surface tones. Without contrast everything blends.
3. **Guide attention with typography** — emphasized styles, heavier weights, larger sizes,
   spacing.
4. **Contain content for emphasis** — group into containers; give the most important content
   ample space and the brightest surface.
5. **Add fluid and natural motion** — shape morph, surface effects, expressive springs.
6. **Leverage component flexibility** — shift components by context; adapt to foldables and
   large screens via canonical layouts.
7. **Combine tactics for hero moments** — brief, surprising, and rare.

## Common mistakes

| Mistake | Correct |
|---|---|
| Bouncy fade or color change | Opacity and color take **effects** springs — damping 1.0, no overshoot, in both schemes. |
| Hand-authored durations for expressive motion | Use spring tokens. Web: convert via the upstream token table. |
| Same corner radius on a container and its child | `inner = outer − padding`. |
| Large or full corners on information-dense components like cards | They clip content. Use a smaller step. |
| Abstract library shapes on text containers | Decorative and image elements only. |
| Emphasized type used as the whole scale | Baseline and emphasized are **used together**; emphasized marks the exception. |
| `outline` on dividers, or on multi-element components like cards | Use `outline variant`. |
| `outline variant` to define a target's boundary | Use `outline`, or a color with 3:1 against surface. |
| `container` roles on text or icons | Containers are fills only. Use the paired `on *` role. |
| Fixed accent colors where contrast matters | They do not adapt to theme. Use `primary`/`secondary`/`tertiary`. |
| Surface color derived from elevation | M3 surfaces are **tone-based**; the +1…+5 overlay model is gone. |
| Different region colors on tablet vs phone | Region role mappings stay constant across breakpoints. |
| Hero moments on every screen | One or two per product. |
| Promising a feature on the user's platform | Availability is uneven — check upstream `platforms.md`. Compose M3 Expressive APIs are still experimental until Compose 1.5.0; MDC-Android and web are in maintenance mode. |

## Where to go deeper (upstream)

The upstream repo has `references/tokens.md`, `references/component-tokens.md`,
`references/motion.md`, `references/shape.md`, `references/typography.md`,
`references/color.md`, `references/layout.md`, `references/interaction.md`, and per-component
files under `references/components/`. Fetch those from GitHub when an exact dp/component value
is needed instead of guessing.
