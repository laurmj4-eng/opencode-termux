# Mobile design laws (condensed playbook)

Condensed from MIT-licensed sources: Appllama app design skill, Code-with-Beto mobile UI /
onboarding / local-first skills, ui-ux-pro-max rule table, and M3 Expressive. See `SOURCES.md`.
Use this when a screen needs depth on native feel, navigation, states, motion, onboarding, or
the final review gate.

## 1. Platform baseline

- **Android**: Material 3 / M3 Expressive, Material Symbols, system back gesture + predictive
  back, dynamic color roles, 48 dp minimum touch target, 4/8 dp spacing grid, edge-to-edge with
  insets (status bar, gesture bar, cutout).
- **iOS / cross-platform**: platform-native controls and type ramp, SF Symbols, 44 pt minimum
  target, safe areas / Dynamic Island / home indicator, continuous corners (`borderCurve:
  'continuous'` on RN), native navigation titles.
- **Cross-platform default stack** (Appllama): Expo + Expo Router, TypeScript, Reanimated +
  Gesture Handler, FlashList, expo-image, safe-area-context. Override only if the project
  already differs.

## 2. Native fidelity laws

1. **Semantic colors, both themes, day one.** System/semantic tokens (Material dynamic colors
   on Android; `Color.ios.*` on iOS). Every screen renders correctly in light AND dark before
   "done". Resolve semantic colors to strings before passing into animated styles.
2. **Native controls over rebuilt ones.** Switch, Slider, SegmentedControl, context menus, date
   pickers, share/photo pickers: use the native control or a faithful wrapper.
3. **Symbol iconography.** Material Symbols on Android; SF Symbols on iOS. Never mix three icon
   families on one screen; never emoji as icons in chrome.
4. **Typography is hierarchy.** Platform type ramp; one display size per screen; tabular numerals
   for counts/times/prices (`fontVariant: ['tabular-nums']` in RN); text selectable on data
   users may copy.
5. **Continuous corners.** One radius scale, nested radii `inner = outer − padding`.
6. **One elevation system.** Shadows express elevation logic, not decoration; no per-card
   random shadows.
7. **Spacing rhythm.** Pick 4 or 8 as base and never leave it; use flex gap; ScrollView padding
   in `contentContainerStyle`, not on the ScrollView.
8. **Safe areas are part of the design.** Verify content scrolled under the status bar /
   Dynamic Island and above the home indicator; check landscape if supported.
9. **Navigation titles belong to the navigator** (large-title collapse behavior included).
10. **Haptics are punctuation.** One light impact/selection tick per user action on the same
    frame as the visual; never the only feedback; never on scroll or in loops.
11. **Format numbers like a product** (`1.4M`, `38k`, `$4.99`), trim trailing zeros, localize
    dates and units.
12. **Root scroll behavior**: screens that can overflow wrap content in a ScrollView with
    automatic content-inset adjustment; use `useWindowDimensions`, not `Dimensions.get()`.

## 3. Navigation laws

Navigation is what a screenshot cannot show; users feel it in ten seconds. Every transition
answers: what is the destination, must the user come back, and what does back (chevron, edge
swipe, Android hardware back) do afterwards?

1. **Push goes deeper, replace moves on.** Push when the user will want to return; replace /
   redirect when coming back would land in a dead state; dismissTo for "finish flow and land".
   Back undoes navigation, never events.
2. **Presentation is meaning.** Self-contained multi-step task → modal with its own
   Cancel/Done; short interruption (filters, pickers, item actions) → form sheet / drag-to-
   dismiss sheet; immersive content → full-screen modal with explicit Close; floating over a
   visible screen → transparent overlay; destructive confirm → action sheet; item actions →
   native context menu; share/web/photo → system controller. A sheet that grows a second step
   was a modal all along; if a link could open it, it is a route.
3. **One-way doors leave the stack.** Sign-in on a wall app, finished onboarding (including
   Skip), a purchase, a completed session: guard with protected routes and `replace`, so back
   can never re-enter the old state. Keep the user's place: sign-in demanded by one action is
   a modal over the screen that completes the action; a paywall dismisses back onto the
   unlocked feature.
4. **Back is blocked in exactly two cases**: an irreversible request in flight (seconds, with
   visible progress) and unsaved work in a modal (ask first). Transient in-screen state
   consumes the first back, then back leaves. Funnels and rating prompts must never trap back.
5. **Tabs are peers.** No slide between tabs; each tab keeps its own stack; re-tapping the
   active tab pops to root; full-attention screens (composer, player, checkout) live above the
   tabs. Deep links land with a real stack underneath. Cold start resolves session state
   before painting (no Login flash before Home).
6. **Copy the grammar, not just the pixels.** Note for each step what it is — push, modal,
   sheet, replace — and keep that consistency across the flow.

## 4. Anti-slop laws

Each is a default ban unless the brand explicitly asks for it and you can say why it fits.

1. **No AI-default styling**: purple/indigo gradient CTAs with glow, glassmorphism on every
   card, mesh-gradient heroes, confetti for minor events, sparkles in headings. Palette,
   materials, and layout come from studied reference screens, not model priors.
2. **One accent, locked.** Same accent on every screen; neutrals carry the app; accent is spent
   on primary action, active state, progress.
3. **One grey family**: warm greys or cool greys, never both.
4. **Shape lock**: one stated radius scale ("actions are pills, cards 16, inputs 8") with no
   violations.
5. **No emoji as iconography** (content in chat-native/playful products only, never chrome).
6. **One label per intent**: pick one phrasing ("Get started", not also "Start now").
7. **Emphasis stays in the family**: weight or italic of the same typeface, not a mixed serif
   word in a sans headline.
8. **Ship full state cycles**: skeletons match final layout shape; empty states are composed
   and explain how to fill them; errors are inline and specific.
9. **Mechanical pre-flight count**: accent hues = 1, radii from the scale, emoji in chrome = 0,
   gradients without brand reason = 0, duplicate labels for one intent = 0.

## 5. States, feedback, and data

- Resolve each screen in **one switch** over `Loading | Empty | Error | Content` (e.g. Kotlin
  sealed interface, Dart `AsyncValue`, RN state enum). Never an `isLoading` + `error` + `data`
  boolean triple.
- **Skeletons** only where the content shape is known; otherwise progressive reveal. Never a
  full-screen spinner for a partial update.
- **Refresh keeps stale content on screen**; show refresh progress non-destructively.
- Empty states distinguish "nothing yet" from "nothing matches this filter", each with its own
  action.
- **Error text from typed failure codes**, never raw `e.toString()`; error near the field or
  inline in the failed region; retry action clearly labelled.
- **Feedback surface ladder**: inline → snackbar → banner → dialog; a modal is earned only by a
  decision that must be resolved now. Prefer soft-delete + Undo over confirmation dialogs;
  handle dismissed dialogs as their own outcome.
- **Optimistic by default** for taps/edits: reflect instantly, reconcile in the background,
  roll back loudly with a message on failure.

## 6. Motion laws

Decide in this order:

1. **Frequency gate.** 100+ interactions/day (tab switch, keyboard, scroll, back) → platform
   default and nothing else; tens/day (press, row select) → near-imperceptible, under 150 ms;
   occasional (sheets, modals, toasts) → standard motion; delight only on rare first-time
   moments. When in doubt, delete the animation.
2. **Name the purpose in one word**: feedback, spatial continuity, state change, preventing a
   jarring cut, explanation, or delight. Data the user is reading never moves for style.
3. **Finger-driven motion is a spring**: start from the live value, carry release velocity,
   project the target so a flick commits, rubber-band past boundaries, stay grabbable
   mid-flight. One vocabulary per app; bounce only with momentum.
4. **Everything else is timing under 300 ms**, strong ease-out (e.g.
   `cubic-bezier(0.23, 1, 0.32, 1)`), never ease-in on entrance. Press feedback on press-in
   (100–150 ms): scale 0.97 on buttons/cards, background highlight on list rows (never scale),
   opacity on bar buttons. Exits are faster than entrances; enter from scale(0.95) + fade,
   never scale(0). Menus grow from their trigger; centered modals exempt.
5. **Gestures stay off the JS thread** (RN worklets/shared values; only call back to JS at
   gesture end); animate `transform`/`opacity` only; no `entering` on recycled list rows; never
   animate a header's height (translate inside a fixed clip); keyboard tracking via
   `react-native-keyboard-controller`, not a guessed duration.
6. **Reduce Motion**: spatial motion collapses to cross-fades; native transitions stay the
   system's.
7. **Bar**: sustained 60 fps through the hero flow on a **release build on the slowest
   supported device**, measured — Expo Go / dev builds hide jank.

## 7. Onboarding, permissions, paywalls

- Find the first moment the app delivers its promise, then delete every decision, permission,
  and wait before it.
- Draft the shortest path to a first result; offer a realistic sample/preview when the real
  task needs setup the user cannot finish on first launch.
- Ask for a permission **at the point it unlocks the action**. Define what still works after
  skip/deny. Preserve the expected path when the user returns mid-flow after killing the app.
- Purchases: show truthfully what the user gets; keep exit and restore discoverable; do not
  change existing entitlement rules in a presentation edit.
- Test: fresh install, completed onboarding, interrupted session, each denied permission.

## 8. Local-first UX

- Pick one real workflow and define what the user can read/change in airplane mode, after
  force-quit, and after an app upgrade.
- Small settings → preferences; related records → structured DB; large media → files. Give
  records stable IDs at creation; write coupled changes in one transaction.
- Schema changes use versioned migrations tested on a representative old DB; recovery tests on
  copies/fixtures.
- Sync contract: local vs remote responsibility, when an edit counts as saved, retries,
  conflicts, duplicate delivery, deletion (tombstones), two-device edits.
- Verify core flow with no network, after relaunch, and after upgrade.

## 9. Accessibility checklist

- Content descriptions on images/icons; `null` for decorative; action-named labels for
  clickable icons ("Play music", not "Triangle").
- 48 dp (Android) / 44 pt (iOS) minimum touch targets.
- Contrast: 4.5:1 normal text, 3:1 large text and UI boundaries; test both themes.
- Focus order top-start → bottom-end; merge descendants for compound rows so a row announces as
  one item; state descriptions for custom states; headings marked as headings.
- Text scaling: verify 200% / Dynamic Type XL without clipping or overlap.
- Motion has a reduced-motion path; no meaning is carried by color or motion alone.

## 10. Per-screen definition of done

- [ ] Studied 10+ real reference screens for this screen type and named the adopted pattern.
- [ ] Navigation answered: push / modal / sheet / overlay / replace; what back does on Android
      and iOS; one-way doors cannot be re-entered with back.
- [ ] Light + dark verified on a device/emulator.
- [ ] Safe areas / cutout / gesture bar verified.
- [ ] Long content, empty, loading, error, offline states designed.
- [ ] Full flow screen-recorded and scrubbed: transitions, presses, modals, keyboard; Reduce
      Motion respected; 60 fps measured on release build.
- [ ] Largest system font does not break layout; selectable text where useful.
- [ ] All tap targets ≥ 44 pt / 48 dp; contrast passes both themes.
- [ ] Assets in one style family, crisp at @3x, no matte halos.
- [ ] Lists virtualized (stable keys), no controlled-input jank, no re-render storms.
