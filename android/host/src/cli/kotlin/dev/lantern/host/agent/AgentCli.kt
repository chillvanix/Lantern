//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

@file:JvmName("AgentCli")

package dev.lantern.host.agent

import dev.lantern.host.Adb
import dev.lantern.host.AndroidAppSocket
import java.io.File
import java.io.IOException
import kotlin.system.exitProcess
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource

private const val USAGE = """Lantern's agent, for apps built without the Lantern SDK (docs/android-no-sdk.md).

  list                 the debuggable apps on the device
  relaunch <package>   restart the app with Lantern in it, from its first line
  attach <package>     put Lantern into the app while it runs

Through Gradle:  ./gradlew -q :host:agent --args="relaunch dev.lantern.demo.nosdk"
The device is ANDROID_SERIAL's, or the only one adb lists."""

/** The command line around [AgentLauncher]: what a person, or a script on a Mac, runs by hand. */
fun main(arguments: Array<String>) {
    val command = arguments.getOrNull(0)
    val packageName = arguments.getOrNull(1)
    val exitCode = try {
        val adb = Adb()
        val serial = System.getProperty("lantern.device") ?: System.getenv("ANDROID_SERIAL") ?: onlyDevice(adb)
        val launcher = AgentLauncher(adb, AgentBundle(File(checkNotNull(System.getProperty("lantern.agent.bundle")) { "Run through Gradle (:host:agent), which passes the agent bundle" })))
        when {
            command == "list" -> launcher.debuggableApps(serial).forEach(::println).let { 0 }
            command == "relaunch" && packageName != null -> launcher.relaunch(serial, packageName).let { reportListening(adb, serial, packageName) }
            command == "attach" && packageName != null -> launcher.attach(serial, packageName).let { reportListening(adb, serial, packageName) }
            else -> println(USAGE).let { 2 }
        }
    } catch (failure: IOException) {
        System.err.println(failure.message)
        1
    }
    exitProcess(exitCode)
}

private fun onlyDevice(adb: Adb): String {
    val devices = adb.devices()
    if (devices.size != 1) throw IOException("${devices.size} devices are connected; choose one with ANDROID_SERIAL.")
    return devices.single().serial
}

/** Waits for the app's Lantern socket, as a host would find it, and says where it is. */
private fun reportListening(adb: Adb, serial: String, packageName: String): Int {
    val start = TimeSource.Monotonic.markNow()
    while (start.elapsedNow() < 15.seconds) {
        val socket: AndroidAppSocket? = adb.lanternSockets(serial).lastOrNull { it.packageName == packageName }
        if (socket != null) {
            println("Lantern is running in $packageName (pid ${socket.pid}). Open Lantern on your Mac or PC to inspect it.")
            return 0
        }
        Thread.sleep(250)
    }
    System.err.println("$packageName didn't start listening; see `adb logcat -s Lantern` for why.")
    return 1
}
