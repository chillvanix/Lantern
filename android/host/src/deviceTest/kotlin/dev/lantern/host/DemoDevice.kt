//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.transport.TcpWireSocket
import dev.lantern.transport.WireConnection
import java.io.File
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The steps every device test takes with the demo app, as a host would: install it, launch
 * it, find its socket in `/proc/net/unix`, and `adb forward` a port to it. [close] removes
 * the forwards it made.
 */
class DemoDevice : AutoCloseable {
    val adb = Adb()
    val serial: String = System.getProperty("lantern.device") ?: adb.devices().first().serial
    private val forwards = mutableListOf<Int>()

    fun install(apk: String?) {
        val file = File(checkNotNull(apk) { "Run through Gradle (:host:deviceTest), which passes the demo's APKs" })
        check(file.isFile) { "No APK at $file" }
        adb.run("-s", serial, "install", "-r", file.path, timeout = 120.seconds)
    }

    fun installDebugDemo() = install(System.getProperty("lantern.demo.debugApk"))

    fun launch(packageName: String = DEMO_PACKAGE) {
        adb.run("-s", serial, "shell", "am", "start", "-W", "-n", "$packageName/dev.lantern.demo.MainActivity")
    }

    /** The app's pid, or `null` while it isn't running (`pidof` then fails). */
    fun pidOf(packageName: String): Int? =
        runCatching { adb.run("-s", serial, "shell", "pidof", packageName).trim().toInt() }.getOrNull()

    /** Starts the app (if it isn't running) and waits for its socket. */
    fun launchAndFindSocket(packageName: String = DEMO_PACKAGE): AndroidAppSocket {
        launch(packageName)
        return findSocket(packageName)
    }

    /** Waits for the socket of [packageName]'s running process, however the app was started. */
    fun findSocket(packageName: String): AndroidAppSocket {
        var found: AndroidAppSocket? = null
        waitUntil("$packageName's Lantern socket", 15.seconds) {
            val pid = pidOf(packageName)
            found = adb.lanternSockets(serial).firstOrNull { it.packageName == packageName && it.pid == pid }
            found != null
        }
        return checkNotNull(found)
    }

    /** A connection to [socket] through a new `adb forward`; the handshake is the caller's. */
    suspend fun connect(socket: AndroidAppSocket): WireConnection {
        val port = adb.forward(serial, socket).also { forwards += it }
        return withContext(Dispatchers.IO) { WireConnection(TcpWireSocket.connect("127.0.0.1", port)) }
    }

    fun waitUntil(what: String, timeout: Duration, condition: () -> Boolean) {
        val start = TimeSource.Monotonic.markNow()
        while (!condition()) {
            check(start.elapsedNow() < timeout) { "Timed out waiting for $what" }
            Thread.sleep(200)
        }
    }

    override fun close() {
        forwards.forEach { adb.removeForward(serial, it) }
        forwards.clear()
    }

    companion object {
        const val DEMO_PACKAGE = "dev.lantern.demo"
    }
}
