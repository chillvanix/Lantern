//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.protocol.LanternService
import dev.lantern.protocol.Platform
import dev.lantern.transport.TcpWireSocket
import dev.lantern.transport.WireConnection
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext

/**
 * A host on this machine and the demo app on a device or emulator, end to end, the way the
 * Windows and Mac hosts reach an Android app (docs/protocol.md §2.3): find the app's socket in
 * `/proc/net/unix`, `adb forward` a port to it, connect and complete the handshake.
 *
 * Needs a device: run with `ANDROID_SERIAL=<serial> ./gradlew :host:deviceTest`, which
 * builds and passes the demo's APKs. Without ANDROID_SERIAL, the first device adb lists.
 */
class AndroidDeviceHandshakeTest {
    private val adb = Adb()
    private val serial = System.getProperty("lantern.device") ?: adb.devices().first().serial
    private val forwards = mutableListOf<Int>()

    @BeforeTest
    fun installTheDemo() {
        install(System.getProperty("lantern.demo.debugApk"))
    }

    @AfterTest
    fun removeForwards() {
        forwards.forEach { adb.removeForward(serial, it) }
    }

    @Test
    fun aHostCompletesTheHandshakeOverAdb() = runBlocking<Unit> {
        val socket = launchAndFindSocket(DEMO_PACKAGE)

        val result = handshake(socket)

        val info = assertIs<HandshakeResult.Connected>(result).appInfo
        assertEquals(DEMO_PACKAGE, info.bundleId)
        assertEquals("Brew", info.appName)
        assertEquals(Platform.Android, info.platform)
        assertEquals("Android", info.systemName)
        assertEquals(LanternService.PROTOCOL_VERSION, info.protocolVersion)
        assertTrue(info.systemVersion.matches(Regex("""\S+ \(API \d+\)""")), info.systemVersion)
        assertEquals("/data/user/0/$DEMO_PACKAGE", info.sandboxPath)
        assertEquals(serial.startsWith("emulator-"), info.isSimulator)
        assertTrue(info.icon != null)
    }

    @Test
    fun theSocketNameCarriesThePidOfTheRunningApp() {
        val socket = launchAndFindSocket(DEMO_PACKAGE)
        assertEquals(socket.pid.toString(), adb.run("-s", serial, "shell", "pidof", DEMO_PACKAGE).trim())
    }

    /**
     * The real SDK inside an app that isn't debuggable: the app runs, Lantern doesn't. The
     * build guard, checked where it matters — on a device, with the platform's own flag.
     */
    @Test
    fun aNonDebuggableAppNeverListens() {
        install(System.getProperty("lantern.demo.nonDebuggableApk"))
        try {
            launch(NON_DEBUGGABLE_PACKAGE)
            waitUntil("the non-debuggable demo is running", 15.seconds) { pidOf(NON_DEBUGGABLE_PACKAGE) != null }
            // Give a would-be listener the time the debuggable build needs, and then some.
            Thread.sleep(2_000)
            val pid = checkNotNull(pidOf(NON_DEBUGGABLE_PACKAGE))
            assertTrue(adb.lanternSockets(serial).none { it.pid == pid }, "A non-debuggable app must not listen")
        } finally {
            adb.run("-s", serial, "uninstall", NON_DEBUGGABLE_PACKAGE)
        }
    }

    // MARK: - Steps

    private fun install(apk: String?) {
        val file = File(checkNotNull(apk) { "Run through Gradle (:host:deviceTest), which passes the demo's APKs" })
        check(file.isFile) { "No APK at $file" }
        adb.run("-s", serial, "install", "-r", file.path, timeout = 120.seconds)
    }

    private fun launch(packageName: String) {
        adb.run("-s", serial, "shell", "am", "start", "-W", "-n", "$packageName/dev.lantern.demo.MainActivity")
    }

    /** The app's pid, or `null` while it isn't running (`pidof` then fails). */
    private fun pidOf(packageName: String): Int? =
        runCatching { adb.run("-s", serial, "shell", "pidof", packageName).trim().toInt() }.getOrNull()

    /** Starts the demo (if it isn't running) and waits for its socket. */
    private fun launchAndFindSocket(packageName: String): AndroidAppSocket {
        launch(packageName)
        var found: AndroidAppSocket? = null
        waitUntil("$packageName's Lantern socket", 15.seconds) {
            val pid = pidOf(packageName)
            found = adb.lanternSockets(serial).firstOrNull { it.packageName == packageName && it.pid == pid }
            found != null
        }
        return checkNotNull(found)
    }

    private suspend fun handshake(socket: AndroidAppSocket): HandshakeResult {
        val port = adb.forward(serial, socket).also { forwards += it }
        val connection = withContext(Dispatchers.IO) { WireConnection(TcpWireSocket.connect("127.0.0.1", port)) }
        return connection.use { HostHandshake.perform(it, hostName = "Lantern device test") }
    }

    private fun waitUntil(what: String, timeout: Duration, condition: () -> Boolean) {
        val start = TimeSource.Monotonic.markNow()
        while (!condition()) {
            check(start.elapsedNow() < timeout) { "Timed out waiting for $what" }
            Thread.sleep(200)
        }
    }

    private companion object {
        const val DEMO_PACKAGE = "dev.lantern.demo"
        const val NON_DEBUGGABLE_PACKAGE = "dev.lantern.demo.nondebuggable"
    }
}
