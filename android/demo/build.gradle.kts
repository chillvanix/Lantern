//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Brew, the sample app: a button for everything Lantern shows, the Android twin of Apps/Demo.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "dev.lantern.demo"
    compileSdk = libs.versions.android.compileSdk.get().toInt()

    defaultConfig {
        applicationId = "dev.lantern.demo"
        minSdk = libs.versions.android.minSdk.get().toInt()
        targetSdk = libs.versions.android.targetSdk.get().toInt()
        versionCode = 1
        versionName = providers.gradleProperty("lantern.sdkVersion").get()
    }

    buildTypes {
        // A debuggable build with the real SDK, signed with the debug key so it installs. The
        // device tests install it next to the debug build to prove that Lantern refuses to
        // start in an app that isn't debuggable, even when the full SDK is in it.
        create("nonDebuggable") {
            initWith(getByName("debug"))
            isDebuggable = false
            applicationIdSuffix = ".nondebuggable"
            matchingFallbacks += "debug"
        }
    }

    buildFeatures {
        compose = true
    }

    lint {
        // Timber's check: Brew logs through android.util.Log on purpose, to show Logcat lines.
        disable += "LogNotTimber"
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

dependencies {
    // The setup an app does: the SDK in debug builds, its no-op twin in release builds.
    debugImplementation(projects.lantern)
    releaseImplementation(projects.lanternNoOp)
    "nonDebuggableImplementation"(projects.lantern)

    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.datastore.preferences)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.material3)
    implementation(libs.kotlinx.coroutines.android)
    // The HTTP clients the network inspector records, next to the platform's HttpURLConnection.
    implementation(libs.okhttp)
    implementation(libs.ktor.client.okhttp)
    // What many apps log and receive pushes with; Lantern shows both.
    implementation(libs.timber)
    implementation(libs.firebase.messaging)
}
