//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import java.time.Duration
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Frames over java.io streams, with coroutines. Plain JVM, so the same code carries an
// Android LocalSocket in the SDK and a TCP socket in a desktop host.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    explicitApi()
    compilerOptions { jvmTarget = JvmTarget.JVM_17 }
}

dependencies {
    api(projects.protocol)
    api(libs.kotlinx.coroutines.core)

    testImplementation(libs.kotlin.test)
}

tasks.test {
    useJUnitPlatform()
    // Socket tests block on I/O; a deadlock must fail the build, not hang it.
    timeout = Duration.ofMinutes(2)
}
