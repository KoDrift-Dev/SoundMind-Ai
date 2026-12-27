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

## "Package conflicts with an existing package" (27 Dec 2026)

Even after uninstall + restart the signed APK failed with this error:
the old debug-signed `com.example.soundmindai` package was still
present on the phone (another user / cloned-app profile), and Android
refuses a same-ID APK signed with a different key. Signing with a
tool/app does not change this — the signature must match the installed
package, and a debug signature can never match your release key.

Fix applied: `applicationId` changed to the final
**`com.kodriftdev.soundmindai`**. Android treats it as a brand-new
app, so it installs clean regardless of any leftover old package
(delete the old SoundMind afterwards if it is still around). This is
also the ID to publish on the Play Store — do not change it again.
Consequences of the ID change: fresh app data (onboarding, taste
profile, downloads list start over; music files on the phone are
untouched and rescanned), and the home-screen widget must be
re-added. The Kotlin `namespace`/package stays
`com.example.soundmindai` on purpose — code identifier only.

Firebase: `google-services.json` now carries a second client entry
for the new package (copied from the old one) so builds do not fail.
Proper cleanup when convenient: in the Firebase console
(soundmind-6b5c8) add an Android app with package
`com.kodriftdev.soundmindai` + the release keystore SHA-1, download
the fresh `google-services.json`, and replace
`android/app/google-services.json`. Until then Crashlytics/Analytics
may still report under the old app registration.

## Before Play Store (later, not now)
- Play Store wants an App Bundle: `flutter build appbundle --release`.
  Google then generates the smallest APK per phone automatically.

## APK size (was ~45 MB, ballooned to 70.8 MB, fixed)

Root cause of the 27 Dec 2026 regression (split arm64 45 -> 70.8 MB,
armeabi-v7a 105 MB): the size-optimization change flipped
`packaging.jniLibs.useLegacyPackaging` from `true` to `false` believing
that compressed the native libraries. It does the opposite: `false`
stores `.so` files UNCOMPRESSED and page-aligned inside the APK
(smaller installed size, much bigger APK file), and FFmpeg's native
libs are the bulk of this app. It is back to `true`, which stores them
compressed in the APK and extracts on install. Do not flip it again.

Also switched FFmpeg from `ffmpeg_kit_flutter_new` (full-gpl: every
codec incl. x264/x265 video) to `ffmpeg_kit_flutter_new_audio`
(audio variant, includes `libmp3lame`). The app only runs FFmpeg for
download conversion: `-vn` strip, MP3 via libmp3lame, WAV pcm, M4A
copy/aac, plus ffprobe on local files - all covered by the audio
variant. After updating, device-test one MP3 download to confirm.

Build for distribution:

```
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
```

Send `app-arm64-v8a-release.apk`. Delete old APKs in
`build/app/outputs/flutter-apk/` first so stale files do not confuse
the size check (the old x86_64 file there predates the regression).

Already enabled: R8 minify + resource shrinking. Also in place:

- Universal release builds only package `armeabi-v7a` + `arm64-v8a`
  native libs (x86_64 emulator libs dropped). With `--split-per-abi`
  the `ndk.abiFilters` are skipped automatically - AGP rejects them
  alongside ABI splits - and each split APK is single-ABI anyway.
- Native libs compressed in the APK (`useLegacyPackaging = true`).
- Library resources limited to English (`resourceConfigurations = ["en"]`).
- Assets listed file-by-file so unused files (e.g. `assets/fonts/c.otf`)
  are not bundled; 3 large fallback GIFs removed (~4.7 MB).

Biggest remaining chunks, if more shrinking is ever needed:

- FFmpeg native libraries remain the largest part of the APK even in
  the audio variant. Removing FFmpeg entirely (native MediaCodec
  conversion) would shrink it most, but is a bigger change.
- `assets/gif/` is ~1.9 MB after removing child/dj/fan GIFs
  (640x640 GIFs shown in ~170-220dp cards). Resizing the remaining
  two to 480px would save a bit more with no visible difference.
- Always distribute the `--split-per-abi` arm64 APK, not the universal
  one — that alone is the biggest saving for users.
