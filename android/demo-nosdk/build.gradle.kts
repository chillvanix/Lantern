//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Brew NoSDK: a debuggable app that has never heard of Lantern, the Android twin of
// Apps/DemoNoSDK. It is what Lantern's agent (:agent) is tried on: nothing in it refers to
// Lantern, yet a host sees its preferences, logs and OkHttp calls once the agent is attached.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "dev.lantern.demo.nosdk"
    compileSdk = libs.versions.android.compileSdk.get().toInt()

    defaultConfig {
        applicationId = "dev.lantern.demo.nosdk"
        minSdk = libs.versions.android.minSdk.get().toInt()
        targetSdk = libs.versions.android.targetSdk.get().toInt()
        versionCode = 1
        versionName = providers.gradleProperty("lantern.sdkVersion").get()
    }

    buildTypes {
        // Two more builds of the same app, each installed next to the debug one by the agent's
        // device tests (:host:deviceTest), under its own application id.
        //
        // Not debuggable: the agent must refuse it, with a reason a person can act on.
        create("nonDebuggable") {
            initWith(getByName("debug"))
            isDebuggable = false
            applicationIdSuffix = ".nondebuggable"
        }
        // With the SDK after all: an app that embeds Lantern starts it itself, and the agent
        // must then stay off, as Inject/ does on iOS.
        create("withSdk") {
            initWith(getByName("debug"))
            applicationIdSuffix = ".withsdk"
            matchingFallbacks += "debug"
        }
    }

    buildFeatures {
        compose = true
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
    // No Lantern dependency of any kind, not even lantern-no-op: that is the point. Only the
    // withSdk build, which proves the embedded SDK wins over the agent, has the SDK.
    "withSdkImplementation"(projects.lantern)

    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.core.ktx)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.material3)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.okhttp)
}
