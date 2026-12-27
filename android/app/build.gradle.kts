import java.io.FileInputStream
import java.util.Properties

// Release signing: reads android/key.properties when present (never committed,
// see docs/release-signing-and-size.md). Without it, release builds fall back
// to the debug key so `flutter run --release` keeps working locally — but a
// debug-signed APK is what triggers "unsafe app" warnings on other phones.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

plugins {
    id("com.android.application")
    // Add the Google services Gradle plugin
    id("com.google.gms.google-services")
    // Add the Firebase Crashlytics Gradle plugin
    id("com.google.firebase.crashlytics")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.soundmindai"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Final applicationId (changed 27 Dec 2026 from com.example.soundmindai).
        // The old ID's debug-signed install lingered on the test phone
        // (other user/clone profile) even after uninstall+restart, so the
        // release-signed APK failed with "package conflicts with an
        // existing package". A new ID installs clean as a fresh app.
        // namespace/Kotlin package intentionally stay com.example.soundmindai:
        // they are code identifiers only and do not affect installation.
        applicationId = "com.kodriftdev.soundmindai"
        minSdk = 24
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // App UI is English-only; dropping library locale resources shrinks the APK.
        resourceConfigurations += listOf("en")
    }

    signingConfigs {
        create("release") {
            if (hasReleaseKeystore) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    packaging {
        jniLibs {
            // MUST stay true for a small APK file: legacy packaging stores
            // native .so libraries COMPRESSED inside the APK (extracted on
            // install). Setting this false stores them uncompressed and
            // page-aligned, which ballooned the split arm64 APK from
            // ~45 MB to 70.8 MB (armeabi-v7a to 105 MB) on 27 Dec 2026 -
            // FFmpeg's native libs are the bulk of the app.
            useLegacyPackaging = true
        }
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                println("WARNING: android/key.properties not found - release APK will be DEBUG-signed (unsafe-app warnings). See docs/release-signing-and-size.md")
                signingConfigs.getByName("debug")
            }
            // Release APKs only need real-phone ABIs; x86_64 is emulator-only
            // and adds several MB of native libraries to a universal APK.
            // BUT ndk.abiFilters cannot coexist with the ABI splits that
            // `flutter build apk --split-per-abi` configures (AGP fails with
            // "Conflicting configuration ... in ndk abiFilters cannot be
            // present when splits abi filters are set"). So only apply the
            // filters to non-split (universal) builds; split builds already
            // produce one small APK per ABI.
            val splitPerAbi = findProperty("split-per-abi")?.toString()?.toBoolean() ?: false
            if (!splitPerAbi) {
                // Universal APK: native libs (FFmpeg + Flutter engine) are
                // packaged for BOTH arm ABIs. For distribution always build
                // --split-per-abi and send app-arm64-v8a-release.apk.
                println("NOTE: universal release APK contains both armeabi-v7a + arm64-v8a native libs and is much larger than a split APK. For the small APK build with: flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64  and send app-arm64-v8a-release.apk")
                ndk {
                    abiFilters += listOf("armeabi-v7a", "arm64-v8a")
                }
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    
    // Import the Firebase BoM
    implementation(platform("com.google.firebase:firebase-bom:34.18.0"))
    
    // Add the dependency for the Firebase SDK for Google Analytics
    implementation("com.google.firebase:firebase-analytics")
}

rootProject.subprojects {
    afterEvaluate {
        if (plugins.hasPlugin("com.android.library")) {
            configure<com.android.build.gradle.LibraryExtension> {
                compileSdk = 37
            }
        }
    }
}
