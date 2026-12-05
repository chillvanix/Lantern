//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import java.time.Duration
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// What a desktop host (the Windows app) needs to reach Android apps: adb, finding Lantern's
// sockets, and the host's side of the handshake. Plain JVM.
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

// Tests against a real device or emulator, kept apart from the unit tests so that
// `./gradlew build` needs no device. Run them with
//   ANDROID_SERIAL=emulator-5554 ./gradlew :host:deviceTest
val deviceTest: SourceSet = sourceSets.create("deviceTest") {
    compileClasspath += sourceSets.main.get().output
    runtimeClasspath += sourceSets.main.get().output
}

configurations[deviceTest.implementationConfigurationName].extendsFrom(configurations.testImplementation.get())
configurations[deviceTest.runtimeOnlyConfigurationName].extendsFrom(configurations.testRuntimeOnly.get())

dependencies {
    api(projects.transport)

    testImplementation(libs.kotlin.test)
}

tasks.withType<Test>().configureEach {
    useJUnitPlatform()
    timeout = Duration.ofMinutes(5)
}

tasks.register<Test>("deviceTest") {
    description = "Installs the demo app on ANDROID_SERIAL and talks to it through adb."
    group = "verification"
    testClassesDirs = deviceTest.output.classesDirs
    classpath = deviceTest.runtimeClasspath
    // The demo's two flavours of build: debuggable, and one that must refuse to start Lantern.
    dependsOn(":demo:assembleDebug", ":demo:assembleNonDebuggable")
    val demoOutputs = rootProject.layout.projectDirectory.dir("demo/build/outputs/apk")
    systemProperty("lantern.demo.debugApk", demoOutputs.file("debug/demo-debug.apk").asFile.path)
    systemProperty("lantern.demo.nonDebuggableApk", demoOutputs.file("nonDebuggable/demo-nonDebuggable.apk").asFile.path)
    providers.environmentVariable("ANDROID_SERIAL").orNull?.let { systemProperty("lantern.device", it) }
    // Talks to a device: never up to date, never from the build cache.
    outputs.upToDateWhen { false }
}
