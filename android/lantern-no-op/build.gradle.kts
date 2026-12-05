//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// The SDK's public API with nothing behind it, for release builds: an app calls Lantern the
// same way in every build type, and its release APK carries no inspector, no socket code and
// no startup initializer.
plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "dev.lantern.android.noop"
    compileSdk = libs.versions.android.compileSdk.get().toInt()

    defaultConfig {
        minSdk = libs.versions.android.minSdk.get().toInt()
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin {
    explicitApi()
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

dependencies {
    // Only for the signature of Lantern.registerDataStore; the app brings DataStore itself.
    compileOnly(libs.androidx.datastore.preferences.core)
    // Only for the signature of addLantern(); the app brings OkHttp itself.
    compileOnly(libs.okhttp)
    // Only for LanternTree's superclass; the app brings Timber itself.
    compileOnly(libs.timber)
}
