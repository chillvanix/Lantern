//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.host.DemoDevice.Companion.DEMO_PACKAGE
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.Platform
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking

/**
 * A host on this machine and the demo app on a device or emulator, end to end, the way the
 * Windows and Mac hosts reach an Android app (docs/protocol.md §2.3): find the app's socket in
 * `/proc/net/unix`, `adb forward` a port to it, connect and complete the handshake.
 *
 * Needs a device: run with `ANDROID_SERIAL=<serial> ./gradlew :host:deviceTest`, which
 * builds and passes the demo's APKs. Without ANDROID_SERIAL, the first device adb lists.
 */
class AndroidDeviceHandshakeTest {
    private val device = DemoDevice()

    @BeforeTest
    fun installTheDemo() {
        device.installDebugDemo()
    }

    @AfterTest
    fun removeForwards() {
        device.close()
    }

    @Test
    fun aHostCompletesTheHandshakeOverAdb() = runBlocking<Unit> {
        val socket = device.launchAndFindSocket()

        val result = device.connect(socket).use { HostHandshake.perform(it, hostName = "Lantern device test") }

        val info = assertIs<HandshakeResult.Connected>(result).appInfo
        assertEquals(DEMO_PACKAGE, info.bundleId)
        assertEquals("Brew", info.appName)
        assertEquals(Platform.Android, info.platform)
        assertEquals("Android", info.systemName)
        assertEquals(LanternService.PROTOCOL_VERSION, info.protocolVersion)
        assertTrue(info.systemVersion.matches(Regex("""\S+ \(API \d+\)""")), info.systemVersion)
        assertEquals("/data/user/0/$DEMO_PACKAGE", info.sandboxPath)
        assertEquals(device.serial.startsWith("emulator-"), info.isSimulator)
        assertTrue(info.icon != null)
    }

    @Test
    fun theSocketNameCarriesThePidOfTheRunningApp() {
        val socket = device.launchAndFindSocket()
        assertEquals(socket.pid, device.pidOf(DEMO_PACKAGE))
    }

    /**
     * The real SDK inside an app that isn't debuggable: the app runs, Lantern doesn't. The
     * build guard, checked where it matters — on a device, with the platform's own flag.
     */
    @Test
    fun aNonDebuggableAppNeverListens() {
        device.install(System.getProperty("lantern.demo.nonDebuggableApk"))
        try {
            device.launch(NON_DEBUGGABLE_PACKAGE)
            device.waitUntil("the non-debuggable demo is running", 15.seconds) { device.pidOf(NON_DEBUGGABLE_PACKAGE) != null }
            // Give a would-be listener the time the debuggable build needs, and then some.
            Thread.sleep(2_000)
            val pid = checkNotNull(device.pidOf(NON_DEBUGGABLE_PACKAGE))
            assertTrue(device.adb.lanternSockets(device.serial).none { it.pid == pid }, "A non-debuggable app must not listen")
        } finally {
            device.adb.run("-s", device.serial, "uninstall", NON_DEBUGGABLE_PACKAGE)
        }
    }

    private companion object {
        const val NON_DEBUGGABLE_PACKAGE = "dev.lantern.demo.nondebuggable"
    }
}
