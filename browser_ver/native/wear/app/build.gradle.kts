plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// browser_ver/native/wear -> repository root
val repoRoot = rootProject.projectDir.resolve("../../..").canonicalFile

android {
    namespace = "io.tamapoke.wear"
    compileSdk = 36
    // Overridable for local builds: -Ptp.ndkVersion=... / -Ptp.cmakeVersion=...
    providers.gradleProperty("tp.ndkVersion").orNull?.let { ndkVersion = it }

    defaultConfig {
        applicationId = "io.tamapoke.wear"
        minSdk = 30
        targetSdk = 34
        versionCode = 1
        versionName = "0.1.0"
        ndk {
            // Galaxy Watch 4-7 run a 32-bit userspace; Pixel Watch is arm64;
            // x86_64 is the Wear OS emulator.
            abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
        }
        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_STL=c++_static")
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            providers.gradleProperty("tp.cmakeVersion").orNull?.let { version = it }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    jvmToolchain(17)
}

// The web game's JS, unmodified, as assets/game/*.js -- plus, for a local
// personal build, whatever sprites you have put in Resources/mons/ (the same
// folder the iOS build bundles). CI has none there, so its APK carries no
// art, exactly like the web build and the Android APK.
val gameAssets = layout.buildDirectory.dir("generated/gameAssets")
val syncGameAssets by tasks.registering(Sync::class) {
    from(repoRoot.resolve("browser_ver/web")) {
        include("*.js")
        exclude("sw.js", "tp_core.js")
        into("game")
    }
    from(repoRoot.resolve("Resources/mons")) {
        include("*.bin")
        into("mons")
    }
    into(gameAssets)
}
// Launcher icon: the shared default egg icon.
val iconRes = layout.buildDirectory.dir("generated/iconRes")
val syncIcon by tasks.registering(Copy::class) {
    from(repoRoot.resolve("Resources/DefaultAppIcon.png")) {
        rename { "ic_launcher.png" }
        into("drawable-nodpi")
    }
    into(iconRes)
}
android.sourceSets["main"].assets.srcDir(gameAssets)
android.sourceSets["main"].res.srcDir(iconRes)
tasks.named("preBuild") { dependsOn(syncGameAssets, syncIcon) }
