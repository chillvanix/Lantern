//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Lantern's agent: the SDK for apps that don't include it, the Android counterpart of Inject/.
// A JVMTI agent (src/main/cpp) that a host loads into any debuggable app with
// `am start --attach-agent-bind` or `am attach-agent`, and that starts the SDK's own code
// (:lantern) inside it, loaded from this module's APK.
//
// The APK is the agent's bundle and is never installed: it is simply the one file that holds
// everything the app needs — the SDK and its Kotlin libraries as dex, Java resources, and the
// native agent for each ABI — built by the tools that build any app. Hosts push it to the
// app's code_cache with `run-as` (docs/android-no-sdk.md); :host's AgentInstaller does that.
plugins {
    alias(libs.plugins.android.application)
}

android {
    namespace = "dev.lantern.android.agent"
    compileSdk = libs.versions.android.compileSdk.get().toInt()
    ndkVersion = libs.versions.android.ndk.get()

    defaultConfig {
        applicationId = "dev.lantern.agent"
        // Android 10: the first release with `am start --attach-agent-bind`, which attaches an
        // agent with the app's class loader before Application.onCreate.
        minSdk = libs.versions.android.agentMinSdk.get().toInt()
        targetSdk = libs.versions.android.targetSdk.get().toInt()
        versionCode = 1
        versionName = providers.gradleProperty("lantern.sdkVersion").get()

        ndk {
            // Every ABI an app process can run as: a 32-bit app on a 64-bit device needs the
            // 32-bit agent, and the CI emulator is x86_64.
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64", "x86")
        }
        externalNativeBuild {
            cmake {
                // JVMTI's header comes with every JDK and not with the NDK. The build reads the
                // one of the JDK running Gradle, so the repository carries no copy of it.
                arguments += "-DLANTERN_JDK_INCLUDE_DIR=${providers.systemProperty("java.home").get()}/include"
                cppFlags += listOf("-std=c++17", "-fno-exceptions", "-fno-rtti")
            }
        }
    }

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
            version = libs.versions.cmake.get()
        }
    }

    buildTypes {
        release {
            // Not shrunk: the agent's Kotlin is called from native code and the SDK is reached by
            // name, and a bundle a host pushes over adb gains little from being smaller.
            isMinifyEnabled = false
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    lint {
        // Checks for an app that is installed, which the bundle never is: the SDK in it runs in
        // the inspected app, with that app's manifest, permissions, icon and target level.
        disable += listOf("NotificationPermission", "MissingApplicationIcon", "OldTargetApi")
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

kotlin {
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

dependencies {
    // The SDK itself, unchanged: the agent only decides when to start it.
    implementation(projects.lantern)
    // The app's own OkHttp, never a copy of the agent's: the interceptor must be of the app's
    // OkHttp to be added to the app's clients.
    compileOnly(libs.okhttp)

    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.okhttp)
}

/** The bundle a host pushes: the release APK, under a name that says what it is. */
val agentBundle = tasks.register<Copy>("agentBundle") {
    description = "Builds the agent bundle (build/agent/lantern-agent.apk) that hosts push to apps."
    group = "build"
    from(layout.buildDirectory.file("outputs/apk/release/agent-release-unsigned.apk"))
    into(layout.buildDirectory.dir("agent"))
    rename { "lantern-agent.apk" }
    dependsOn("assembleRelease")
}

tasks.named("assemble") { dependsOn(agentBundle) }
