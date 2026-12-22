# Building & repackaging APKs on Termux

Grounded in the verified toolchain and scripts in this repo (Termux/Android, no root).
Local paths below are repo-root-relative: from another cwd, prefix them with
`$CYBERSTRIKE_REPO_ROOT/`.

## 1. What the Termux side actually has

Checked on this host (`command -v`): `aapt`, `aapt2`, `d8`, `zipalign`, `apksigner`,
`keytool`, `javac`, `java`, `adb` are present. **Not present**: `gradle`, `kotlinc`,
`sdkmanager`, `adb` requires a connected device / wireless debugging to be useful.

- `SDK_JAR` default in the local script: `/system/framework/framework-res.apk`
  (Android's own resources give `aapt` its `-I` include).
- Kotlin + Jetpack Compose, Flutter, and React Native builds need Gradle / their SDK on a
  host machine (or another environment that has them). Check before promising a build.

## 2. Path A — Java + WebView shell (`work/apk/`)

Local reference: `work/apk/build-apk.sh` (executable), `work/apk/AndroidManifest.xml`,
`work/apk/src/com/cyberstrike/oneclick/MainActivity.java`, `work/apk/res/...`.

Pipeline used by the script:

1. **Compile Android stubs** (`javac -d build/stubs $(find stubs -name '*.java')`,
   `jar cf build/stubs.jar -C build/stubs .`) — compile-time-only copies of
   `Activity`, `View`, `WebView`, `CookieManager`, `Toast`, etc., so no Android SDK jar is
   needed for compilation.
2. **Compile app classes**:
   `javac --release 8 -cp build/stubs.jar -d build/classes src/.../MainActivity.java`
3. **Dex**:
   `d8 --min-api 23 --output build/dex build/classes/com/cyberstrike/oneclick/*.class`
4. **Resources + manifest**:
   `aapt package -f -M AndroidManifest.xml -S res -I "$SDK_JAR" -F build/unsigned.apk`
5. **Add dex**:
   `( cd build/dex && aapt add ../unsigned.apk classes.dex )`
6. **Align + sign**:
   `zipalign -f 4 build/unsigned.apk build/aligned.apk`
   `keytool -genkeypair -keystore debug.keystore -storetype PKCS12 -storepass android ...`
   `apksigner sign --ks debug.keystore --ks-key-alias androiddebugkey --ks-pass pass:android --key-pass pass:android --out build/<App>.apk build/aligned.apk`
7. **Verify**:
   `apksigner verify --verbose --print-certs build/<App>.apk`
   `aapt dump badging build/<App>.apk | head -8`

Manifest notes from the local reference: declare only needed permissions (`INTERNET`),
`minSdkVersion` / `targetSdkVersion`, launcher activity with `exported="true"`,
`usesCleartextTraffic="true"` only for local/test HTTP.

## 3. Path B — Repackage an existing APK (apktool + dex swap)

Local reference: `vpn-evidence/tnt-noload-xray-20261220/scripts/build-apk-0784.sh`.

1. Decode the base APK to a work tree with the apktool jar (`apktool.yml` records version
   info). Patch resources/assets/`apktool.yml` (`versionCode`, `versionName`) — not the source.
2. Rebuild: `java -jar build/apktool-arm.jar b build/base-dec -o build/base-mod-v17.apk -f`.
3. Add/swap a dex payload with Python `zipfile` (check the dex entry name does not already
   exist; keep compression `ZIP_DEFLATED`).
4. Align + sign:
   `zipalign -f -P 16 4 in.apk out-aligned.apk`
   `apksigner sign --ks <ks> --ks-pass ... --key-pass ... --ks-key-alias <alias> --out <out.apk> <in-aligned.apk>`
5. Verify:
   `aapt2 dump badging <out.apk> | head -1`
   `apksigner verify --verbose <out.apk>` (v1/v2/v3 scheme lines)
   `apksigner verify --print-certs <out.apk>` (SHA-256 digest)
   `zipalign -c -P 16 4 <out.apk>`
   plus a Python check of asset/dex hashes and expected JSON fields.

Notes:
- Use `aapt2 dump badging` (as above) or `aapt dump badging` — both exist locally.
- Keep keystores and passwords out of shared artifacts; for real releases use a dedicated
  keystore and secret storage.
- `zipalign -P 16` aligns uncompressed native libs to 16 KiB pages for modern devices.

## 4. Pre-flight / post-build checklist

- [ ] Tool check: `command -v javac d8 aapt aapt2 zipalign apksigner keytool java`.
- [ ] `aapt dump badging` shows expected package, versionCode/versionName, permissions, and
      launchable activity.
- [ ] `apksigner verify --verbose --print-certs` verifies; SHA-256 fingerprint recorded.
- [ ] `zipalign -c -P 16 4 <apk>` returns OK for repacked APKs.
- [ ] Same keystore as the previous build if updating an installed app (otherwise signature
      mismatch → uninstall required).
- [ ] No secrets/passwords committed; debug keys clearly named.
