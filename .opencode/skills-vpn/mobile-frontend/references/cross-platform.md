# Cross-platform mobile frontend notes (Flutter / React Native)

Condensed from MIT-licensed repos: [evanca/flutter-ai-rules](https://github.com/evanca/flutter-ai-rules),
[zakariaf/Flutter-Skills](https://github.com/zakariaf/Flutter-Skills),
[Appllama/appllama-skills](https://github.com/Appllama/appllama-skills). See `SOURCES.md`.

## Flutter

### Structure (feature-first)
- `lib/features/<feature>/{data,domain,presentation}`; shared code in `lib/core/` or
  `lib/shared/`; state management holder may be ViewModel / Notifier / Bloc / Cubit depending
  on the project — stay consistent.
- Data layer: repositories call services/data sources; UI never talks to a database or HTTP
  client directly.

### Design system
- Tokens live in `lib/theme/` only: primitives named by measured value (e.g. `neutral12`),
  semantic slots named by role (`surface`, `onSurface`, `primary`). Widgets read semantic
  tokens through a `ThemeExtension` with an asserting `of(context)`.
- No raw `Color(0x…)`, `Colors.*`, `Curves.*`, or `Duration(...)` outside `lib/theme/`
  (except `Colors.transparent` / zero durations).
- Motion: the theme owns animation durations; reduced motion means zero-duration transitions.
  Do not rely on `NoSplash` alone to remove motion.

### Layout and navigation
- Adapt to constraints, not platform checks: `LayoutBuilder` and
  `MediaQuery.sizeOf` / `paddingOf` / `viewInsetsOf` (use `.sizeOf` etc. to limit rebuilds).
- Material 3 window size classes: compact `< 600`, medium `600–840`, expanded `840–1200`,
  large `1200–1600`, extra-large `≥ 1600` logical px.
- List-detail: single-pane navigation on compact, side-by-side on wide; preserve selection.
- One `GoRouter` in `lib/routing/`, wired through `MaterialApp.router`. Deep-link identity in
  path params, never `state.extra` (extra is null on cold start/deep link; screens must
  refetch by id when extra is null). `context.go` replaces the stack; `context.push` stacks a
  screen you expect to pop back from. Guards/redirects are pure functions; watch auth state
  with a refresh listenable; bottom-nav/rail shells via `StatefulShellRoute.indexedStack`.
- `PopScope` for back handling; notification payload → route location mapping.

### States and data
- One switch over `AsyncValue` (loading / error / data), never `isLoading` + `error` + `data`
  booleans. Delayed skeleton shaped like the result; refresh keeps stale content; empty states
  distinguish "nothing yet" from "nothing matches filter"; typed `Failure` messages; retry
  invalidates the provider; surface ladder inline → snackbar → banner → dialog; soft-delete +
  Undo instead of confirmation; handle `showDialog` null dismissal as its own outcome.
- Local persistence (Drift/SQLite): confine drift/sqlite imports to the data layer behind
  DAOs; map rows to immutable value objects; invariants in schema (STRICT, CHECK, FK, unique
  indexes); pragmas (foreign_keys, WAL) in `beforeOpen`; one transaction per mutation;
  persist-before-publish; keyset pagination over OFFSET; migrations tested on old DB.
- `flutter build apk --release` (requires Flutter SDK); split ABI/per ABI if needed; verify
  signing config for release.

### Testing
- Unit tests for repositories/state, widget tests for state rendering, golden tests for
  design-system widgets, integration/patrol for flows; accessibility checks (semantics labels,
  text scale).

## React Native / Expo

- Router: Expo Router; push for deeper screens, replace for one-way doors, modal/sheet
  presentation by meaning; deep links must build a real back stack.
- Motion: Reanimated worklets + shared values from live gesture value; `transform`/`opacity`
  only; reduced-motion fallback; list rows must not use `entering` animations.
- Lists: FlashList with stable `keyExtractor`/`getItemType`; `expo-image` with
  `recyclingKey` in lists; size images to the target view.
- Safe area: `react-native-safe-area-context`; semantic system colors (`Color.ios.*`,
  Material dynamic colors on Android) for light/dark; never pass semantic color objects into
  animated styles — resolve to strings first.
- State: server state in TanStack Query (or project equivalent); small atomic client store;
  ephemeral UI state local; optimistic updates with loud rollback.
- Release: measure 60 fps on a release build on the slowest device; EAS / prebuild + Gradle for
  APK output.
