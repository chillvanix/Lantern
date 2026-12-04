//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// The wire protocol of docs/protocol.md in Kotlin. No platform code at all: the Android SDK
// uses the `android` variant, desktop hosts (the Windows app) the `jvm` one.
plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kotlin.multiplatform.library)
    alias(libs.plugins.kotlin.serialization)
}

kotlin {
    explicitApi()

    jvm {
        compilerOptions { jvmTarget = JvmTarget.JVM_17 }
    }

    android {
        namespace = "dev.lantern.protocol"
        compileSdk = libs.versions.android.compileSdk.get().toInt()
        minSdk = libs.versions.android.minSdk.get().toInt()
        compilerOptions { jvmTarget = JvmTarget.JVM_17 }
        // The common tests run on the Android variant too: same code, a different runtime library.
        withHostTest {}
    }

    sourceSets {
        commonMain.dependencies {
            api(libs.kotlinx.serialization.json)
            api(libs.kotlinx.io.bytestring)
        }
        commonTest.dependencies {
            implementation(libs.kotlin.test)
        }
    }
}

// The golden fixtures are the single source of truth shared with the Swift implementation:
// the tests read them where they live, at the repository root, instead of from a copy.
tasks.named<Test>("jvmTest") {
    val fixtures = rootProject.layout.projectDirectory.dir("../Tests/Fixtures/protocol")
    inputs.dir(fixtures).withPropertyName("protocolFixtures").withPathSensitivity(PathSensitivity.RELATIVE)
    systemProperty("lantern.fixtures", fixtures.asFile.absolutePath)
}
