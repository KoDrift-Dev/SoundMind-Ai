# Release signing + APK size

## Why other phones say "unsafe app"

The release APK was signed with the **debug key**. Android/Play Protect
distrusts debug-signed apps, and some phones refuse to install them at all.
Fix = sign every release APK with your own release keystore (below).
Even then, an APK installed outside the Play Store can show a one-time
Play Protect "unknown app" prompt — that is normal for sideloading and
disappears once the app is published on the Play Store.

## One-time setup (do this on your PC, passwords are yours only)

1. Create the keystore (keep it OUTSIDE the repo folder):

   ```
   keytool -genkeypair -v -keystore C:\Users\YourName\soundmind-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias soundmind
   ```

   It asks for a keystore password, your name/org details, and a key
   password (press Enter to reuse the keystore password).
   `keytool` ships with the JDK / Android Studio JBR — if it is not on
   PATH, use the full path to `keytool.exe` inside your JDK `bin` folder.

2. Copy `android/key.properties.example` to `android/key.properties` and
   fill in your passwords, alias, and the keystore path (forward slashes).

3. **Back up the .jks file + passwords somewhere safe** (e.g. Google Drive
   private folder + password manager). If you lose them you can never ship
   an update that installs over the existing app — users would have to
   uninstall first. Never commit `key.properties` or the `.jks`
   (both are gitignored) and never share them.

4. Build the signed APK:

   ```
   flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
   ```

   Send users `app-arm64-v8a-release.apk` (almost every modern phone).
   If `android/key.properties` is missing the build prints a WARNING and
   falls back to the debug key — that APK must not be distributed.

Note: the first release-signed APK will not install over the old
debug-signed one (different signature) — uninstall the old app first,
once. After that, updates install normally.

## Before Play Store (later, not now)

- `applicationId` is still `com.example.soundmindai`. Pick a final ID
  (e.g. `com.kodriftdev.soundmind`) **before** publishing; changing it
  later means a brand-new listing. Changing it also requires
  re-registering the app in Firebase (new `google-services.json`).
- Play Store wants an App Bundle: `flutter build appbundle --release`.
  Google then generates the smallest APK per phone automatically.

## APK size (was ~45 MB)

Which file you look at matters more than any optimization:

| Build | File | Approx size |
|---|---|---|
| `--split-per-abi` | `app-arm64-v8a-release.apk` | ~40 MB (send this one) |
| `--split-per-abi` | `app-armeabi-v7a-release.apk` | ~38 MB (old 32-bit phones) |
| universal (no split flag) | `app-release.apk` | ~70 MB (both ABIs inside) |

The universal APK is bigger because the native libraries (FFmpeg +
Flutter engine, the largest part of the app) are packaged twice, once
per ABI. A ~70 MB `app-release.apk` after optimization is therefore
not a regression vs the old ~45 MB split APK - compare split-to-split.
Also delete old APKs in `build/app/outputs/flutter-apk/` before
checking sizes; stale files from earlier builds sit next to new ones.

Already enabled: R8 minify + resource shrinking. Added in this change:

- Universal release builds only package `armeabi-v7a` + `arm64-v8a`
  native libs (x86_64 emulator libs dropped). With `--split-per-abi`
  the `ndk.abiFilters` are skipped automatically — AGP rejects them
  alongside ABI splits — and each split APK is single-ABI anyway; add
  `--target-platform android-arm,android-arm64` so no x86_64 split is
  produced at all.
- Native libs are compressed in the APK (`useLegacyPackaging = false`,
  `extractNativeLibs=false`) instead of stored uncompressed.
- Library resources limited to English (`resourceConfigurations = ["en"]`).
- Assets listed file-by-file so unused files (e.g. `assets/fonts/c.otf`)
  are not bundled.

Biggest remaining chunks, if more shrinking is ever needed:

- `ffmpeg_kit_flutter_new` native libraries (download MP3/WAV conversion)
  — the single largest part of the APK. A smaller FFmpeg variant exists
  but must be device-tested for MP3 (`libmp3lame`) conversion before
  switching; do not swap blindly.
- `assets/gif/` is ~1.9 MB after removing child/dj/fan GIFs
  (640x640 GIFs shown in ~170-220dp cards). Resizing the remaining
  two to 480px would save a bit more with no visible difference.
- Always distribute the `--split-per-abi` arm64 APK, not the universal
  one — that alone is the biggest saving for users.
