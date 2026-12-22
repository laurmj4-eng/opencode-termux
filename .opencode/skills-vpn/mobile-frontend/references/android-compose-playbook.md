# Android frontend playbook (Compose + architecture)

Condensed from [new-silvermoon/awesome-android-agent-skills](https://github.com/new-silvermoon/awesome-android-agent-skills)
(Apache-2.0): architecture, viewmodel, compose-ui, data-layer, retrofit, navigation,
accessibility, testing, coil, performance, gradle. See `SOURCES.md`.

## 1. Architecture (Clean / Guide to App Architecture)

Dependencies flow inward/downward.

- **UI layer**: Activities, Fragments, Composables, ViewModels. Depends on domain (or data in
  simple apps). Never on data implementation details.
- **Domain layer** (recommended): use cases + domain models, pure Kotlin, no `android.*`
  imports. Depends on repository interfaces.
- **Data layer**: repository implementations, local data sources (Room DAOs), remote data
  sources (Retrofit APIs). Depends only on external sources/libraries.

**Hilt**: `@HiltAndroidApp` on Application; `@AndroidEntryPoint` on Activities/Fragments;
`@HiltViewModel` + constructor injection for ViewModels; `@Module @InstallIn(SingletonComponent::class)`
for app-wide singletons; `@Binds` in an abstract class for interface bindings.

**Modularization (production)**: `:app`, `:core:model` (pure Kotlin), `:core:data`,
`:core:domain`, `:core:ui` (shared Composables/theme/resources), `:feature:<name>` depending on
`:core:domain` + `:core:ui`.

Checklist: domain has no Android dependencies; repository functions are main-safe suspend
functions; ViewModels expose `StateFlow`; UI renders immutable state.

## 2. ViewModel and state

- Owns UI state and business logic; survives configuration changes; exposes immutable APIs.
- UI state as a sealed interface (`Loading | Success(data) | Error(message) | Empty`) in a
  `StateFlow`. Kotlin 2.3+ explicit backing fields:

  ```kotlin
  val uiState: StateFlow<UiState>
      field = MutableStateFlow(UiState.Loading)
  ```

  Update atomically with `uiState.update { it.copy(...) }` (explicit backing fields) or
  `_uiState.update { ... }` on older Kotlin.
- One-off events (navigation, snackbars) in a `SharedFlow`, not inside persistent state.
- Compose collects with `collectAsStateWithLifecycle()`.

## 3. Jetpack Compose UI

1. **State hoisting** — composables are stateless where possible: state flows down, events flow
   up. Screen-level composable reads ViewModel state and passes values + callbacks down.
2. **Modifiers** — `modifier: Modifier = Modifier` first optional parameter, applied to the
   root layout element. Ordering matters (`padding().clickable()` vs `clickable().padding()`).
3. **Performance** — `remember` for expensive calculations; `derivedStateOf` when a fast-
   changing source only matters at a threshold (e.g. scroll position → "jump to top" button);
   method references or remembered lambdas to keep children skippable; avoid backward writes.
4. **Theming** — `MaterialTheme.colorScheme` / `MaterialTheme.typography`; no hardcoded colors
   or text styles; shared components in a design-system file (e.g. `DesignSystem.kt`).
5. **Previews** — private `@Preview(showBackground = true)` for every public composable with
   static dummy data, light and dark.
6. **Lists** — `LazyColumn`/`LazyRow` with stable `key` and `contentType`; avoid unstable
   lambdas; keep item content small.

## 4. Navigation

- **Navigation Compose / Navigation 3** with serializable route keys; keys are the navigation
  state; back stack is explicit. Navigation 3 (`androidx.navigation3`) is state-driven; avoid
  mixing two navigation models in one app.
- **Back stack semantics**: push = deeper; `replace`/clear = one-way door; popToRoot for tab
  re-tap; deep links construct a real back stack.
- **Tabs**: ≤ 5 peers, each keeps its own stack; full-attention screens (composer, player,
  checkout) sit in the root stack above the tabs.
- **Adaptive**: list-detail becomes side-by-side when width classes allow; preserve selection
  across size changes.

## 5. Accessibility checklist

- `Image` / `Icon`: meaningful `contentDescription`; decorative → `null`; clickable icon
  description names the action ("Play music"), not the shape ("Triangle").
- Touch targets: minimum **48x48dp** (wrap small visuals in a larger `Box`/padding).
- Contrast: 4.5:1 normal text, 3:1 large text and icons.
- Focus order and semantics: logical top-start → bottom-end; group compound rows with
  `Modifier.semantics(mergeDescendants = true)`; `stateDescription` for custom states; mark
  section titles with `semantics { heading() }`.
- Test with TalkBack and font scale (200%).

## 6. Testing

- JVM unit tests for ViewModels, use cases, repositories (Coroutine test dispatcher).
- Compose UI tests (`createComposeRule`) for state rendering, navigation, and semantics.
- Instrumentation / emulator tests for flows that need Android framework; golden/screenshot
  tests where the project has them.
- Run the project's own test command and quote raw output; do not declare green without it.

## 7. Images

- Coil (`AsyncImage`) with explicit sizing and placeholders; crossfade optional; provide
  `contentDescription`; avoid decoding full-size images into small views.

## 8. Performance

- Measure → optimize → re-measure. Baseline profiles + startup profiles; R8 minify +
  resource shrinking in release; remove unused code/resources.
- Lazy lists with keys, stable types, and `derivedStateOf` for thresholded UI.
- Gradle: configuration cache, build cache, parallel execution; keep `debug` fast and verify
  `release` separately.

## 9. Build and Gradle logic

- Version catalogs (`libs.versions.toml`) for dependencies; `buildTypes { release { isMinifyEnabled
  = true; isShrinkResources = true } }`.
- Signing config reads keystore path/passwords from environment or untracked properties —
  never hardcoded in git.
- Flavors for dev/staging/prod; each flavor gets its own `applicationIdSuffix` and config.
- Checklist: `./gradlew assembleDebug`, `./gradlew assembleRelease`, `./gradlew test`, lint.

## 10. Compose / XML migration hints

- Migrate screen-by-screen; wrap legacy `View` in `AndroidView` inside Compose, or host Compose
  in XML via `ComposeView`.
- Keep one theme source (Material 3 tokens) for both Compose and Views during migration.
- Replace XML selectors/animation XML with Compose state + modifiers only after parity tests.
