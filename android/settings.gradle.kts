//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode = RepositoriesMode.FAIL_ON_PROJECT_REPOS
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "lantern-android"

enableFeaturePreview("TYPESAFE_PROJECT_ACCESSORS")

// The wire protocol: models, JSON rules and framing. Pure Kotlin, shared by the SDK and by
// desktop hosts (the Windows app).
include(":protocol")
// Frames over blocking streams, with coroutines. JVM, so it serves an Android socket and a
// desktop TCP socket alike.
include(":transport")
// What a desktop host needs to reach Android apps: adb, socket discovery, the handshake.
include(":host")
// The Android SDK, and its no-op twin for release builds.
include(":lantern")
include(":lantern-no-op")
// A sample app with a button for every feature.
include(":demo")
// Lantern for apps without the SDK: a JVMTI agent that starts the SDK inside any debuggable
// app, and the same kind of sample app with no Lantern dependency at all to try it on.
include(":agent")
include(":demo-nosdk")
