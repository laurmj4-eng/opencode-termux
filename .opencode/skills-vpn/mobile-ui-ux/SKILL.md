---
name: mobile-ui-ux
description: 'Design/review mobile APK UI/UX: Material 3 Expressive, design tokens, navigation, onboarding, motion, accessibility, anti-slop QA for Android, Flutter, React Native. Triggers: mobile ui, apk ui, app screen, material 3.'
---

# Mobile UI/UX (APK)

VPN-persona skill for mobile interface design and review. It decides **what a screen should
show and why**; `mobile-frontend` implements it and `mobile-backend` owns the data behind it.
Source repos and licenses: `references/SOURCES.md`.

## When to use

- Design or audit Android APK screens and flows: home, list/detail, settings, onboarding,
  paywall, empty/loading/error states.
- Choose a visual system and tokens: Material 3 / M3 Expressive for Android, iOS HIG rules for
  cross-platform parity.
- Review a screenshot, a running emulator/device, or a Compose / Flutter / React Native screen
  for usability, native feel, and accessibility.

Skip for pure API/database work or web-only CSS.

## Non-negotiables

1. **Study before you draw.** Look at 10+ real reference screens of the same screen type and
   name the pattern you adopt before writing a spec or code.
2. **One accent, one grey family, one radius scale, one icon family.** The accent is spent on
   primary action, active state, and progress only. Material Symbols on Android, SF Symbols on
   iOS; never emoji as chrome.
3. **System controls first.** Use the platform control or a faithful wrapper: Switch, Slider,
   SegmentedControl, pickers, sheets, action sheets, context menus, system share/photo picker.
4. **Design every state, not the happy path.** Loading (skeleton shaped like the result),
   empty (composed and says how to fill it), error (inline, specific, retry), offline, success.
5. **Motion earns its place.** Most-frequent interactions get the platform default and nothing
   else; spatial springs for movement, effects springs for color/opacity; respect Reduce Motion.
6. **Accessibility is a gate, not a polish pass.** 4.5:1 contrast for small text and 3:1 for
   large text/UI boundaries, 44 pt (iOS) / 48 dp (Android) tap targets, readable at 200% text
   scale, screen-reader labels and order, never color alone to carry meaning.

## Workflow

1. **Frame the screen.** Platform, stack (Compose, Flutter, React Native/Expo, WebView shell),
   primary task, target devices, existing design system. Detect the stack; never assume it.
2. **Choose the language.** Android: Material 3 Expressive (`references/m3-expressive.md`).
   Cross-platform: platform-native controls and type ramps (`references/mobile-design-laws.md`).
3. **Define tokens before screens.** Color roles (`primary` / `secondary` / `tertiary` + paired
   `on-*` roles, tone-based surfaces), type scale (baseline + emphasized as the exception),
   spacing rhythm (4 or 8 dp base), shape scale (0/4/8/12/16/20/28/32/48/full;
   `inner = outer − padding`), one elevation system.
4. **Draw the flow, not the page.** For every transition say what the destination is, whether
   the user must come back, and what back does. Push = deeper; replace = one-way door (sign-in,
   onboarding done, purchase); modal / sheet / overlay by meaning.
5. **Specify states and feedback.** One switch over loading/empty/error/content; refresh keeps
   stale content on screen; errors come from typed codes, not raw exception strings; Undo over
   confirmation dialogs; feedback ladder inline → snackbar → banner → dialog.
6. **Apply motion laws.** Frequency gate first: 100+/day → platform default, nothing; tens/day
   → under 150 ms; occasional → standard motion; rare first-time moments → delight. Press
   feedback fires on press-in (100–150 ms). Finger-driven interactions use a spring from the
   live value and release velocity.
7. **Run the anti-slop count.** Accent hues = 1; radii all from the stated scale; emoji in
   chrome = 0; gradients without a brand reason = 0; two labels for one intent = 0; icon
   families = 1. A failed count is a fix, not a judgment call.
8. **Verify on device, not in code review.** Light + dark, smallest and largest supported width,
   long content, largest system font, software keyboard, screen-reader order, full-motion screen
   recording scrubbed frame by frame, 60 fps on a release build on the slowest supported device.

## Deliverable shape

- Quote M3 values from `references/m3-expressive.md` as **From M3:**; write your own numbers as
  **Design decision (not in M3):**. Never present a plausible invented token as official M3.
- For a review, order findings by user impact: screen → rule → what breaks → minimal fix → how
  you verified it. Mark anything not verified on a live build as unverified.

## References

| Need | File |
|---|---|
| Native fidelity, navigation, anti-slop, motion, onboarding, per-screen definition of done | `references/mobile-design-laws.md` |
| M3 Expressive tactics, tokens, motion, common mistakes | `references/m3-expressive.md` |
| Stack guideline tables (Jetpack Compose, React Native, Flutter) | `references/stacks/` |
| Source repos, stars, licenses | `references/SOURCES.md` |

## Related skills

`mobile-frontend` (implementation), `mobile-backend` (data/auth/push),
`vpn-config-builder` (only when the app embeds VPN profiles).
