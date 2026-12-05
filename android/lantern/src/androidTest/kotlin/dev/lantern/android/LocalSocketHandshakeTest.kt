//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import android.net.LocalSocket
import android.net.LocalSocketAddress
import android.os.Build
import android.os.Process
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.android.runtime.LocalWireSocket
import dev.lantern.protocol.AppChannel
import dev.lantern.protocol.AppDeviceMessage
import dev.lantern.protocol.AppHostMessage
import dev.lantern.protocol.LanternService
import dev.lantern.protocol.Platform
import dev.lantern.transport.WireConnection
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.runner.RunWith

/**
 * The SDK on a real Android runtime: the AndroidX Startup initializer started it in this
 * (debuggable) test process, it listens on the abstract socket of docs/protocol.md §2.3, and
 * it lets its own uid in. Connections from adb are covered by the host's device tests.
 */
@RunWith(AndroidJUnit4::class)
class LocalSocketHandshakeTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val socketName = LanternService.androidSocketName(context.packageName, Process.myPid())

    @Test
    fun startsWithTheProcessAndIntroducesTheApp() = runBlocking<Unit> {
        assertTrue(Lantern.isRunning, "AndroidX Startup should have started Lantern")

        val hello = handshake()
        val info = hello.appInfo
        assertEquals(context.packageName, info.bundleId)
        assertEquals(Platform.Android, info.platform)
        assertEquals(LanternService.PROTOCOL_VERSION, info.protocolVersion)
        assertEquals("Android", info.systemName)
        assertEquals("${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})", info.systemVersion)
        assertEquals(context.dataDir.absolutePath, info.sandboxPath)
        assertTrue(info.launchDate.toEpochMilliseconds() <= System.currentTimeMillis())
        assertTrue(info.icon != null, "The launcher icon should be rendered")
    }

    @Test
    fun aStopReleasesTheSocketForTheNextStart() = runBlocking<Unit> {
        Lantern.stop()
        Lantern.start(context)
        // The new runtime binds on its own coroutine; give it a moment, then talk to it.
        val hello = withTimeout(5_000) { untilConnected { handshake() } }
        assertEquals(context.packageName, hello.appInfo.bundleId)
    }

    private suspend fun <T> untilConnected(attempt: suspend () -> T): T {
        while (true) {
            try {
                return attempt()
            } catch (_: IOException) {
                delay(50)
            }
        }
    }

    private suspend fun handshake(): AppDeviceMessage.Hello {
        val socket = LocalSocket().apply { connect(LocalSocketAddress(socketName)) }
        WireConnection(LocalWireSocket(socket)).use { connection ->
            connection.send(AppChannel.encodeHost(AppHostMessage.Hello("Instrumented test", LanternService.PROTOCOL_VERSION)))
            val reply = withTimeout(5_000) { connection.incoming.first() }
            return assertIs<AppDeviceMessage.Hello>(AppChannel.decodeDevice(reply))
        }
    }
}
