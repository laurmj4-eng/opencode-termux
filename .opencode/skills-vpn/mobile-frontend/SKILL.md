---
name: mobile-frontend
description: 'Build/review mobile APK frontends: Kotlin + Jetpack Compose, Material 3, architecture, navigation, performance, testing, Gradle/R8, and Termux aapt2/d8/apksigner packaging. Triggers: android app, apk build, compose ui.'
---

# Mobile Frontend (APK)

VPN-persona skill for building the client side of a mobile APK. Pairs with `mobile-ui-ux`
(design system, screens, QA) and `mobile-backend` (API contract, auth, sync). Sources and
licenses: `references/SOURCES.md`.

## When to use

- Build or refactor an Android APK: Kotlin + Jetpack Compose, legacy XML Views, Flutter, or
  React Native / Expo.
- Debug build failures, APK size/performance, manifest/permissions, signing, or repackaging.
- Review a mobile frontend PR for architecture, state hoisting, navigation, accessibility,
  and tests.

## Stack detection

| Evidence | Stack | Build |
|---|---|---|
| `settings.gradle*` / `build.gradle*` + `AndroidManifest.xml` + `src/main/java|kotlin` | Native Android (Kotlin/Java) | `./gradlew assembleDebug` / `assembleRelease` |
| `pubspec.yaml` + `lib/main.dart` | Flutter | `flutter build apk --release` (needs Flutter SDK) |
| `package.json` with `react-native`/`expo` + `app.json` | React Native / Expo | `npx expo prebuild` + Gradle or EAS |
| `AndroidManifest.xml` + stubs + `build-apk.sh` | SDK-less Java APK (Termux) | see `references/termux-apk-build.md` |
| `apktool.yml` working tree + APK | Repackage existing APK | `java -jar apktool.jar b <dir>` |

Detect first; never assume a stack. Never claim a build succeeded without the tool's raw output.

## Native Android (Compose) workflow

1. **Architecture.** UI → ViewModel (`StateFlow<UiState>`) → domain → data (Repository = single
   source of truth). Hilt for DI. Domain layer is pure Kotlin (no `android.*` imports). For
   production size, split `:app`, `:core:model`, `:core:domain`, `:core:data`, `:core:ui`, and
   `:feature:<name>`.
2. **Compose rules.** Stateless composables with hoisted state (`value` down, `onEvent` up);
   `modifier: Modifier = Modifier` as the first optional parameter, applied at the root;
   `remember` for expensive work and `derivedStateOf` for thresholded state; method references
   or remembered lambdas; `MaterialTheme.colorScheme` / `typography`, never hardcoded values;
   private `@Preview` for every public composable (light + dark).
3. **Navigation.** Navigation Compose (or Navigation 3) with type-safe / serializable routes;
   bottom nav ≤ 5 peers, each tab keeps its own stack, re-tap pops to root; full-attention
   screens live above the tabs; deep links land with a real back stack; one-way doors
   (onboarding, sign-in, purchase) replace so back cannot re-enter.
4. **Lists, images, performance.** `LazyColumn` with stable `key` and `contentType`; images via
   Coil with right-sized sources and crossfade only in lists when useful; no heavy work in
   composition; measure release builds (baseline profiles, R8 minify + resource shrinking,
   startup profile); debug builds hide jank.
5. **Resources & manifest.** Minimum permissions in `AndroidManifest.xml`;
   `usesCleartextTraffic` only in debug/local harness; adaptive icons, vector drawables,
   `values/themes.xml` with a Material 3 parent; never ship plaintext secrets, keystore
   passwords, or debug signing in release.
6. **Testing.** JVM unit tests for ViewModels/repositories, Compose UI tests for
   navigation/state, screenshot/golden checks where set up, accessibility checks (labels,
   touch targets, font scale). Quote the actual pass/fail output.
7. **Release.** `assembleRelease` signed with a keystore kept out of git; `apksigner verify
   --print-certs`; `aapt dump badging` for version/permissions; bump `versionCode` /
   `versionName`.

## Termux / Android APK path

Termux has `javac`, `aapt`/`aapt2`, `d8`, `zipalign`, `apksigner`, `keytool`, and `adb`; it has
**no** `gradle` or `kotlinc`. Two verified local paths live in this repo — paths below are
repo-root-relative, so from another cwd prefix them with `$CYBERSTRIKE_REPO_ROOT/` (details in
`references/termux-apk-build.md`):

- **Java + WebView shell**: `$CYBERSTRIKE_REPO_ROOT/work/apk/build-apk.sh` +
  `work/apk/AndroidManifest.xml` + `work/apk/src/com/cyberstrike/oneclick/MainActivity.java`
  (javac → d8 → aapt → zipalign → apksigner).
- **Repackaging an existing APK**:
  `$CYBERSTRIKE_REPO_ROOT/vpn-evidence/tnt-noload-xray-20261220/scripts/build-apk-0784.sh`
  (apktool jar + asset patch + version bump + re-sign).

Kotlin/Compose or Flutter builds need a host/Gradle toolchain; check for it first and report
the missing tool instead of faking a build.

## Cross-platform (Flutter / React Native)

- **Flutter**: feature-first layers (`lib/features/<feature>/{data,domain,presentation}`),
  tokens in `lib/theme/` through a `ThemeExtension`, one `GoRouter` in `lib/routing/`, state in
  one switch over `AsyncValue` (loading/empty/error/content), `LayoutBuilder` +
  `MediaQuery.sizeOf` breakpoints (Material 3 window classes: compact < 600, medium 600–840,
  expanded 840–1200), Drift/SQLite behind DAOs, golden + integration tests.
- **React Native / Expo**: Expo Router with push/replace/modal by meaning, Reanimated +
  Gesture Handler for finger-driven springs, FlashList for lists, semantic system colors for
  light/dark, safe-area-context, native controls, release-build FPS measurement.
- Common: adapt to available width, never use platform checks to pick a layout; all state
  cycles; 44 pt / 48 dp targets; system font scaling.

## Definition of done

- [ ] Builds with the documented command and the raw build output is quoted.
- [ ] `apksigner verify` passes (release path); `aapt dump badging` shows expected
      version/permissions.
- [ ] Light/dark, small/large width, font scale XL, rotation/safe areas, keyboard verified on a
      device or emulator.
- [ ] No secrets/keys in the APK or repo; permissions minimal; cleartext HTTP limited to local
      test builds.
- [ ] Tests run and the actual pass/fail output is quoted.

## References

| Need | File |
|---|---|
| Compose, architecture, navigation, performance, accessibility, testing | `references/android-compose-playbook.md` |
| Termux aapt/d8/apksigner build and apktool repackage recipes | `references/termux-apk-build.md` |
| Flutter and React Native notes | `references/cross-platform.md` |
| Source repos, stars, licenses | `references/SOURCES.md` |

## Related skills

`mobile-ui-ux` (design and QA), `mobile-backend` (API/auth/sync/push),
`networking` (TLS, reverse proxy, tunnel), `security-reporting` (findings write-up).
