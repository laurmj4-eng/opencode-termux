# Mobile frontend skill sources (GitHub OSINT, 2026-12-22)

## Used as sources (permissive licenses)

| Source | Stars | License | What was used |
|---|---|---|---|
| [new-silvermoon/awesome-android-agent-skills](https://github.com/new-silvermoon/awesome-android-agent-skills) | 1,030 | Apache-2.0 | 17 Android skills: `android-architecture`, `android-viewmodel`, `compose-ui`, `android-data-layer`, `android-retrofit`, `android-compose-navigation` (Navigation 3), `android-accessibility`, `android-testing`, `android-coil-compose`, `compose-performance-audit`, `gradle-build-performance`, `android-gradle-logic`, `xml-to-compose-migration`; condensed into `android-compose-playbook.md` |
| [evanca/flutter-ai-rules](https://github.com/evanca/flutter-ai-rules) | 683 | MIT | Flutter architecture-feature-first, accessibility/inclusive design, Firebase messaging notes |
| [zakariaf/Flutter-Skills](https://github.com/zakariaf/Flutter-Skills) | 83 | MIT | Adaptive layout, design-system token structure, router rules, persistence, UI states, release notes |
| [Appllama/appllama-skills](https://github.com/Appllama/appllama-skills) | 6,301 | MIT | React Native/Expo native-fidelity, navigation, motion, state architecture, performance laws |

## Reviewed, not vendored

| Source | Stars | License | Why |
|---|---|---|---|
| [aldefy/compose-skill](https://github.com/aldefy/compose-skill) | 615 | NOASSERTION | Compose guidance; no clear license for vendoring |
| [AThevon/genjutsu](https://github.com/AThevon/genjutsu) | 1,043 | NOASSERTION | Compose motion ideas; license not clear |
| [nextlevelbuilder/ui-ux-pro-max-skill](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill) | 166,508 | MIT | Stack CSVs vendored in the sibling `mobile-ui-ux` skill |

## Local reference paths (verified in this repo)

Repo-root-relative: prefix with `$CYBERSTRIKE_REPO_ROOT/` when the session cwd is another
folder.

- `work/apk/build-apk.sh` — Java + WebView stub APK pipeline on Termux
  (javac → d8 → aapt → zipalign → apksigner).
- `vpn-evidence/tnt-noload-xray-20261220/scripts/build-apk-0784.sh` — apktool repackage +
  asset patch + version bump + re-sign + verify.
- `work/apk/AndroidManifest.xml`, `work/apk/src/com/cyberstrike/oneclick/MainActivity.java`.

If an upstream source conflicts with the local build script or Termux tool availability,
follow the local verified script and note the difference.
