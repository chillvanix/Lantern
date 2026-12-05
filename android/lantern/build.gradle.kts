//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// The Android SDK. Apps add it as a debug dependency and :lantern-no-op for release builds;
// it also refuses to start in an app that isn't debuggable (BuildGuard).
plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "dev.lantern.android"
    compileSdk = libs.versions.android.compileSdk.get().toInt()

    defaultConfig {
        minSdk = libs.versions.android.minSdk.get().toInt()
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // Kept in apps that shrink their debug builds: what the SDK reaches by reflection.
        consumerProguardFiles("consumer-rules.pro")
        buildConfigField("String", "SDK_VERSION", "\"${providers.gradleProperty("lantern.sdkVersion").get()}\"")
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    lint {
        // Timber's own lint check, which comes with the optional LanternTree's dependency: the
        // SDK can't log through Timber, since most apps don't have it.
        disable += "LogNotTimber"
    }

    testOptions {
        // android.util.Log in code under JVM tests returns 0 instead of throwing.
        unitTests.isReturnDefaultValues = true
        // The push templates hosts offer for Android apps, which every one must be a payload
        // the SDK delivers (PushTemplatesTest).
        unitTests.all { test ->
            val templates = rootProject.layout.projectDirectory.file("../Tests/Fixtures/push/android-templates.json")
            test.inputs.file(templates).withPropertyName("pushTemplates").withPathSensitivity(PathSensitivity.RELATIVE)
            test.systemProperty("lantern.pushTemplates", templates.asFile.absolutePath)
        }
    }
}

kotlin {
    explicitApi()
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

dependencies {
    implementation(projects.transport)
    implementation(libs.androidx.startup)
    // Only for apps that hand Lantern their DataStore (Lantern.registerDataStore): the SDK
    // never brings DataStore into an app, and reads DataStore files without it.
    compileOnly(libs.androidx.datastore.preferences.core)
    // Only for apps that build their clients with addLantern(); an app without OkHttp never
    // loads a class that refers to it.
    compileOnly(libs.okhttp)
    // Only for apps that plant LanternTree; an app without Timber never loads it.
    compileOnly(libs.timber)

    testImplementation(libs.kotlin.test.junit)
    // The real DataStore, to write files the SDK must read and to stand behind a registered instance.
    testImplementation(libs.androidx.datastore.preferences.core)
    // The three HTTP stacks the network inspector supports, against a real local server.
    testImplementation(libs.okhttp)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.ktor.client.okhttp)
    testImplementation(libs.timber)

    androidTestImplementation(libs.kotlin.test.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.androidx.test.junit)
    androidTestImplementation(libs.androidx.datastore.preferences)
    androidTestImplementation(libs.okhttp)
    androidTestImplementation(libs.okhttp.mockwebserver)
    androidTestImplementation(libs.timber)
    // To play an app with Firebase Messaging: pushes must reach its FirebaseMessagingService.
    androidTestImplementation(libs.firebase.messaging)
}
